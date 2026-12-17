import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
// import { OpenFgaService } from '@app/global/open-fga/open-fga.service';
import { PasswordHashService } from '@app/global/utility/cryptography/password-hash.service';
import { BadRequestException, ForbiddenException, Injectable, InternalServerErrorException, Logger, Optional } from '@nestjs/common';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { Request } from 'express';
import { CaseAccessGateService, announceCaseAccessChanged } from '@app/global/case-access';
import { KafkaGlobalService } from '@app/global/utility/kafka/kafka.shared.service';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { ACCESS_LIMIT_OLD_SQL, ACCESS_LIMIT_REFUSAL_CODES, writeAccessLimitAudit } from './access-limit-audit';
import { ACCESS_LIMIT_DATE_RE, effectiveZone, readCaseZones, startOfNextDayUtc } from './access-limit-zone';
import { AccessLimitListReq, AccessLimitSetReq, HighlightPrefsQuery, HighlightPrefsReq, HighlightPrefsRes, UiModeQuery } from '../../../interfaces/team-setup.interface';
import { dbFailureReply } from '../../db-failure-reply';
import { CaseMemberExportRow, CaseMemberFindReq, CaseMemberImportResultRow, CaseMembersBulkAddReq, CaseMembersBulkAddRes, CaseMembersExportReq, CaseMembersExportRes } from '../../../interfaces/team-setup.interface';
import { anyAccessDay, todayInZone, toImportRows } from './case-members-import';
import {
    ACCOUNT_LOCKED, CASE_FIND_SQL, CASE_PEOPLE_SQL, CHANGE_USER_ROLE, CaseFindResult, CasePerson, NOT_CASE_ADMIN, PEOPLE, PEOPLE_DENIED, accountLockOf,
    missingPeopleKey, readAccountScope,
} from '../../../modules/team/people-card.middleware';
import { RoleGrantRefusal, roleGrantRefusal } from '../../../modules/permission/role-grant-guard';
import { caseUserRow, sameId } from '../team-access';
import { CASE_ADMIN_ROLE_ID, effectiveCaseMode } from '@app/permissions';
import { PgRowQuery } from '@app/platform-cloud';
import { CASE_ADMINS_ON_TEAM_SQL, CASE_ADMIN_TARGET_REFUSAL, caseAdminIds, caseAdminsOfCase, isSuperAdminRequest, refuseCaseAdminTargets } from '../case-admin-target';
import { caseOfTeam, refuseTeam, teamInCase, teamsOfCase } from '../team-case-scope';
import { isDeadlock, rolesBusy } from '../../permission/roles-busy';
import { TeamBuilderReq, TeamBuilderRes, UserBuilderReq, UserBuilderRes, teamSetup, teamSetupRes, UserDeleteReq, UserDeleteRes, TeamDeleteReq, TeamDeleteRes, UiModeReq, UiModeRes } from 'apps/coreapi/src/interfaces/team-setup.interface';

/** The jUsers items of an assignteam request (an array, or the JSON text the SP also accepts); null when malformed. */
function assignedItems(jUsers: unknown): Array<{ u: string; t?: unknown; r?: unknown }> | null {
    let list: unknown = jUsers;
    if (typeof list === 'string') {
        try { list = JSON.parse(list); } catch { return null; }
    }
    if (!Array.isArray(list) || list.some((p) => !p || typeof p !== 'object' || typeof (p as any).u !== 'string')) return null;
    return list as Array<{ u: string; t?: unknown; r?: unknown }>;
}

/** Task 27 fix 3 (I1): u, t and r in lowercase, as et_admin_case_teamsetup compares them as text. */
function lowerItem(p: { u: string; t?: unknown; r?: unknown }): { u: string; t?: unknown; r?: unknown } {
    const low = (v: unknown) => (typeof v === 'string' ? v.toLowerCase() : v);
    const out: { u: string; t?: unknown; r?: unknown } = { ...p, u: p.u.toLowerCase() };
    if ('t' in p) out.t = low(p.t);
    if ('r' in p) out.r = low(p.r);
    return out;
}

/**
 * A refusal row of et_case_members_bulk_add / et_case_members_export ({ msg -1, value }): 400 for 'Invalid request',
 * 403 'Not allowed' for anything else. Only these two fixed texts reach the client.
 */
function refuseFunctionAnswer(row: any): void {
    if (Number(row?.msg) === 1) return;
    if (row?.value === 'Invalid request') throw new BadRequestException({ msg: -1, value: 'Invalid request' });
    throw new ForbiddenException({ msg: -1, value: 'Not allowed' });
}

/** What a userbuilder caller may do; null = nothing. 'case-admin-create': a new account, made by a case admin. */
export type UserBuilderAccess = 'admin' | 'self' | 'case-admin' | 'case-admin-create' | null;

/** The 403 of a missing People key (People card, 2026-12-11): the { msg, value } body of this route plus the key. */
function refusePeopleKey(key: string): never {
    const message = PEOPLE_DENIED[key] ?? 'You do not have permission to do this in this case.';
    throw new ForbiddenException({ msg: -1, value: message, message, cCode: 'permission_denied', cKey: key });
}

/** The 403 of a role a case admin may not give (Roles and access card, owner R2), whatever keys are on. */
function refuseRoleGrant(refusal: RoleGrantRefusal): never {
    throw new ForbiddenException({ msg: -1, value: refusal.message, ...refusal });
}

/** The 403 of an account a case admin may not change (owner P2 (a), 2026-12-11), whatever keys are on. */
function refuseAccount(lock: keyof typeof ACCOUNT_LOCKED): never {
    const message = ACCOUNT_LOCKED[lock];
    throw new ForbiddenException({ msg: -1, value: message, message, cCode: 'account_locked', cLock: lock });
}

@Injectable()
export class TeamSetupService {

  private readonly logger = new Logger(TeamSetupService.name);
    /** kafka (Task 24): CASE-ACCESS-CHANGED after a write that can end someone's access, so open live rooms are re-checked. */
    constructor(private db: DbService, private passHash: PasswordHashService, public rds: RedisDbService, private gate: CaseAccessGateService,
        @Optional() private readonly kafka?: KafkaGlobalService,
        @Optional() private readonly eventLog?: EventLogService
        // , private openFgaService: OpenFgaService
    ) { }


    async caseBuilder(body: TeamBuilderReq, req?: Request): Promise<TeamBuilderRes> {
        // Task 27 fix 3 (C1): only 'N' (create, under body.nCaseid) and 'E' (a team of body.nCaseid) run here, for every
        // caller. et_teambuilder 'E' / 'D' act on the team id alone; 'D' goes through teamdelete. The request DTO already
        // refuses 'D'; this covers a direct caller.
        if (body.permission !== 'N' && body.permission !== 'E') refuseTeam();
        if (body.permission === 'E' && !(await teamInCase(this.db, body.nTeamid, body.nCaseid))) refuseTeam();
        let res = await this.db.executeRef('teambuilder', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return dbFailureReply(this.logger, 'teambuilder', 'Creation failed', res)
        }
    }


    async deleteTeam(body: TeamDeleteReq, req?: Request): Promise<TeamDeleteRes> {
        // Task 27 fix 3 (C1): the request names no case; et_teambuilder 'D' runs with the team's own case (2026-12-06f
        // scopes the delete to it). An unknown team, or a failed lookup, is refused before the SP.
        const nCaseid = await caseOfTeam(this.db, body.nTeamid);
        if (!nCaseid) refuseTeam();
        // Task 27 I2: et_teambuilder 'D' removes every TeamRelation row of the team; only a super admin may remove
        // another Case Admin that way (a missing request is not a super admin).
        if (!isSuperAdminRequest(req)) {
            refuseCaseAdminTargets(await caseAdminIds(this.db, CASE_ADMINS_ON_TEAM_SQL, [body.nTeamid, CASE_ADMIN_ROLE_ID]), body.nMasterid);
        }
        body.permission = 'D';
        let res = await this.db.executeRef('teambuilder', { ...body, nCaseid });
        if (res.success) {
            // the request names no case: every case, everyone
            void announceCaseAccessChanged(this.kafka, null, []);
            return res.data[0][0];
        } else {
            return dbFailureReply(this.logger, 'teambuilder', 'Deletion failed', res)
        }
    }

    async userBuilder(body: UserBuilderReq, req: Request): Promise<UserBuilderRes> {
        const { access, target, account } = await this.resolveUserBuilderAccess(body, !!req?.['isAdmin']);
        if (!access) {
            throw new ForbiddenException({ msg: -1, value: 'Not allowed to change this user' });
        }
        if (access === 'case-admin') {
            if (account) {
                const failed = await this.caseAdminAccountSave(body, target, account.profile);
                if (failed) return failed;
            }
            return this.caseAdminTeamUpdate(body, target);
        }
        if (access === 'self') {
            // A user's own profile save never changes their case, team or role.
            delete body.nTeamid;
            delete body.nRoleid;
            delete body.nCaseid;
        }
        try {
            if (body.cPassword) {
                body.cPassword = await this.passHash.hashPassword(body.cPassword);
            }
            let res = await this.db.executeRef('userbuilder', body);
            if (res.success) {
                if (body.nTeamid) {
                    let teamObj = Object.assign(body, { nUserid: res.data[0][0]["nUserid"] });
                    const team = await this.db.executeRef('user_team_management', teamObj);
                    // Migration E review E1: the team step can deadlock with a role change from the global page on
                    // the same person and case (40P01; PostgreSQL rolled the team step back). The profile save above
                    // stands; the admin is told to try again. No automatic retry.
                    if (!team?.success && isDeadlock(team?.error)) {
                        return rolesBusy();
                    }
                    if (team?.success) void announceCaseAccessChanged(this.kafka, body.nCaseid ?? null, [teamObj.nUserid]);
                }
                return res.data[0][0];
            } else {
                return dbFailureReply(this.logger, 'userbuilder', 'Creation failed', res)
            }
        } catch (error) {
            return dbFailureReply(this.logger, 'userbuilder', 'Creation failed', error)
        }

    }


    /**
     * Who may do what through userbuilder:
     *  - global admin: create / edit any user, team and role (unchanged);
     *  - the user themself ('E' on their own id): profile fields only;
     *  - an active Case Admin of body.nCaseid, on one of that case's teams, with View case and the key of every change
     *    (People and teams card, 2026-12-11): a new account (Create new user), someone new to the case (Add existing
     *    user to case), another team (Move user between teams), another role of a member (Change a user's role), a
     *    member's name, email or time zone (Edit user), a password (Set a user's password). An account change is only
     *    for a member of this case who is in no other case and is not a case admin (owner P2 (a)); never a super admin;
     *  - anyone else: nothing.
     */
    async userBuilderAccess(body: UserBuilderReq, isAdmin: boolean): Promise<UserBuilderAccess> {
        return (await this.resolveUserBuilderAccess(body, isAdmin)).access;
    }

    /** userBuilderAccess plus, for 'case-admin', the target's et_case_user_info row and whether the account changes. */
    private async resolveUserBuilderAccess(body: UserBuilderReq, isAdmin: boolean): Promise<{ access: UserBuilderAccess; target?: any; account?: { profile: boolean } }> {
        const denied = { access: null };
        if (isAdmin) return { access: 'admin' };
        if (body.permission !== 'E' && body.permission !== 'N') return denied;
        if (body.permission === 'E' && sameId(body.nUserid, body.nMasterid)) return { access: 'self' };
        if (!body.nCaseid || !body.nTeamid) return denied;
        if (!(await isCaseAdmin(this.db, body.nCaseid, body.nMasterid))) return denied;

        // A new account: no id, Create new user (checked before anything else is read), on a team of the case.
        if (body.permission === 'N') {
            if (body.nUserid) return denied;
            await this.requirePeopleKeys(body, [PEOPLE.CREATE_USER]);
            if (!(await this.teamOfCase(body))) return denied;
            await this.requireRoleGivable(body, null);
            return { access: 'case-admin-create' };
        }
        if (!body.nUserid) return denied;
        if (!(await this.teamOfCase(body))) return denied;

        // Existing user, member of the case or not (et_user_team_management inserts the TeamRelation when there is
        // none); an unknown id or a global admin is refused.
        const target = await caseUserRow(this.db, body.nCaseid, body.nUserid);
        if (!target || target.isAdmin) return denied;
        const same = (a: any, b: any) => String(a ?? '').trim().toLowerCase() === String(b ?? '').trim().toLowerCase();
        const member = !!(target.nTeamid || target.nRoleid);
        const profile = !same(target.cFname, body.cFname) || !same(target.cLname, body.cLname) || !same(target.cEmail, body.cEmail)
            || (target.nTZid !== null && target.nTZid !== undefined && Number(body.nTZid) !== Number(target.nTZid));
        const password = !!body.cPassword;
        const keys: string[] = [];
        if (profile) keys.push(PEOPLE.EDIT_USER);
        if (password) keys.push(PEOPLE.SET_PASSWORD);
        if (!member) keys.push(PEOPLE.ADD_EXISTING);
        if (member && !sameId(target.nTeamid, body.nTeamid)) keys.push(PEOPLE.MOVE_USER);
        if (member && body.nRoleid && !sameId(target.nRoleid, body.nRoleid)) keys.push(CHANGE_USER_ROLE);
        await this.requirePeopleKeys(body, keys);
        // A case admin's role change is the demotion caseAdminTeamUpdate refuses (Task 27 I2), with its own sentence.
        if (body.nRoleid && (!member || !sameId(target.nRoleid, body.nRoleid)) && !sameId(target.nRoleid, CASE_ADMIN_ROLE_ID)) {
            await this.requireRoleGivable(body, member ? target.nRoleid : null);
        }
        if (!profile && !password) return { access: 'case-admin', target };

        const lock = accountLockOf(target, await readAccountScope(this.db, body.nUserid, body.nCaseid, CASE_ADMIN_ROLE_ID));
        if (lock) refuseAccount(lock);
        return { access: 'case-admin', target, account: { profile } };
    }

    /** View case and every one of `keys` for the caller in body.nCaseid; a missing one is refused with its sentence. */
    private async requirePeopleKeys(body: UserBuilderReq, keys: readonly string[]): Promise<void> {
        const missing = await missingPeopleKey(this.db, body.nCaseid, body.nMasterid, keys);
        if (missing === NOT_CASE_ADMIN) throw new ForbiddenException({ msg: -1, value: 'Not allowed to change this user' });
        if (missing) refusePeopleKey(missing);
    }

    /**
     * Roles and access card (owner R2): the role a case admin gives (a new account, someone new to the case, another
     * role) is never the Case Admin role or one based on it, and every key it adds to `was` (the person's role in the
     * case, null = none) is one the case admin holds. No role sent = nothing to check.
     */
    private async requireRoleGivable(body: UserBuilderReq, was: string | null): Promise<void> {
        if (!body.nRoleid) return;
        const refusal = await roleGrantRefusal(this.db, body.nCaseid, body.nMasterid, body.nRoleid, was);
        if (refusal) refuseRoleGrant(refusal);
    }

    /** True when body.nTeamid is a team of body.nCaseid (combo_teams). */
    private async teamOfCase(body: UserBuilderReq): Promise<boolean> {
        const teams = await this.db.executeRef('combo_teams', { nCaseid: body.nCaseid });
        const caseTeams: any[] = teams?.success ? teams.data?.[0] ?? [] : [];
        return caseTeams.some((t) => sameId(t?.nTeamid, body.nTeamid));
    }

    /**
     * A case admin's change to a member's account (People card, owner P2 (a)): et_userbuilder 'E' with the new name,
     * email and time zone when they changed (Edit user), else the stored ones, and the new password when one is sent; the
     * picture always stays as it is. The answer to return when the save did not happen, else null (the team step follows).
     */
    private async caseAdminAccountSave(body: UserBuilderReq, target: any, profile: boolean): Promise<UserBuilderRes | null> {
        const params = {
            nUserid: target.nUserid ?? body.nUserid,
            cFname: profile ? body.cFname : target.cFname,
            cLname: profile ? body.cLname : target.cLname,
            cEmail: profile ? body.cEmail : target.cEmail,
            nTZid: profile ? body.nTZid : target.nTZid,
            cProfile: target.cProfile ?? null,
            cPassword: body.cPassword ? await this.passHash.hashPassword(body.cPassword) : '',
            permission: 'E',
            nMasterid: body.nMasterid,
        };
        let res: any;
        try {
            res = await this.db.executeRef('userbuilder', params);
        } catch {
            return { msg: -1, value: 'Update failed' };
        }
        if (!res?.success) return { msg: -1, value: 'Update failed' };
        const first = res.data?.[0]?.[0];
        if (Number(first?.msg) !== 1) return { msg: -1, value: typeof first?.value === 'string' ? first.value : 'Update failed' };
        return null;
    }

    /**
     * Case-admin edit: only the user's team / role in that case changes, never UserMaster.
     * A missing nRoleid keeps the current role (the legacy dialog omits it when the role
     * control is disabled); passing it through would null the role in TeamRelation.
     */
    private async caseAdminTeamUpdate(body: UserBuilderReq, target: any): Promise<UserBuilderRes> {
        const { nUserid, nTeamid, nCaseid, nMasterid } = body;
        const nRoleid = body.nRoleid || target?.nRoleid || undefined;
        // Task 27 I2: a role other than Case Admin for someone who holds Case Admin in the case is a demotion: only a
        // super admin may do that (this path is never one). Keeping or re-sending the Case Admin role is a team move.
        if (!sameId(nRoleid, CASE_ADMIN_ROLE_ID)) {
            const admins = await caseAdminsOfCase(this.db, nCaseid);
            refuseCaseAdminTargets(admins && admins.filter((id) => sameId(id, nUserid)), nMasterid);
        }
        const res = await this.db.executeRef('user_team_management', { nUserid, nTeamid, nRoleid, nCaseid, nMasterid });
        if (res.success) {
            void announceCaseAccessChanged(this.kafka, nCaseid, [nUserid]);
            return { ...res.data[0][0], nUserid, nTeamid };
        }
        if (isDeadlock(res.error)) {
            // Migration E review E1: a deadlock with a role change from the global page (40P01): nothing was written.
            return rolesBusy();
        }
        return dbFailureReply(this.logger, 'user_team_management', 'Update failed', res);
    }


    async teamAssignment(body: teamSetup, req?: Request): Promise<teamSetupRes> {
        // Task 27 I2: et_admin_case_teamsetup removes every member missing from jUsers (a move keeps the role). Only a
        // super admin may leave another Case Admin out (a missing request is not a super admin).
        // Task 27 fix 3 (I1): et_admin_case_teamsetup matches jUsers as text against the lowercase uuid, so a Case Admin
        // counts as kept only when sent exactly that way; every id then reaches the SP in lowercase.
        // A malformed jUsers is refused for every caller (the request DTO already requires an array).
        const items = assignedItems(body.jUsers);
        if (!items) throw new ForbiddenException({ msg: -1, value: CASE_ADMIN_TARGET_REFUSAL });
        if (!isSuperAdminRequest(req)) {
            const admins = await caseAdminsOfCase(this.db, body.nCaseid);
            const kept = items.map((p) => p.u);
            refuseCaseAdminTargets(admins && admins.filter((id) => !kept.includes(String(id).toLowerCase())), body.nMasterid);
        }
        // Task 27 fix 3 (C1): every team id must be a team of body.nCaseid (et_admin_case_teamsetup writes it as given).
        const caseTeams = await teamsOfCase(this.db, body.nCaseid);
        if (!caseTeams || items.some((p) => !caseTeams.includes(String(p.t ?? '').toLowerCase()))) refuseTeam();
        body.jUsers = items.map(lowerItem) as any;
        try {
            let res = await this.db.executeRef('admin_case_teamsetup', body);
            if (res.success) {
                /*this.db.executeRef('admin_case_teamsetup_permissions', { nCaseid: body.nCaseid, nMasterid: body.nMasterid }).then(() => {
                    console.log('Background task completed successfully');
                }).catch((error) => {
                    console.error('Background task failed', error);
                });*/
                this.createCaseTuples(body);
                void announceCaseAccessChanged(this.kafka, body.nCaseid, []);
                return res.data[0][0];
            } else {
                return dbFailureReply(this.logger, 'admin_case_teamsetup', 'Update failed', res)
            }
        } catch (error) {
            return dbFailureReply(this.logger, 'admin_case_teamsetup', 'Update failed', error)
        }

    }

    /**
     * Case Users Import (owner 2026-12-10): adds the people of a file to the case through et_case_members_bulk_add, which
     * decides every row (insert only: an existing member is never moved or changed) and, on a real run, logs the
     * result under cRequestId, so the same id again returns the stored rows (bReplay) and adds nobody. bSuper comes
     * from the signed-in session, never from the request (the function also reads it from UserMaster).
     * A refusal is 403 (400 for a request the function cannot read); a failure is 500 without the database text.
     * Only a real run that added somebody re-opens their access (gate + CASE-ACCESS-CHANGED); a dry run or a replay
     * changes nothing.
     */
    async bulkAddMembers(body: CaseMembersBulkAddReq, req?: Request): Promise<CaseMembersBulkAddRes | { msg: -1; value: string }> {
        let zone = 'UTC';
        if (anyAccessDay(body.jRows)) {
            const zones = await readCaseZones(this.db, [body.nCaseid]);
            if (!zones) throw new InternalServerErrorException({ msg: -1, value: 'Could not read the case time zone' });
            zone = effectiveZone(zones.get(String(body.nCaseid).toLowerCase()));
        }
        const params = {
            nCaseid: body.nCaseid, nMasterid: body.nMasterid, bSuper: isSuperAdminRequest(req), bDryRun: body.bDryRun,
            cRequestId: body.cRequestId, cFile: body.cFile ?? null, jRows: toImportRows(body.jRows, zone, todayInZone(zone)),
        };
        let res: any;
        try {
            res = await this.db.executeRef('case_members_bulk_add', params);
        } catch {
            throw new InternalServerErrorException({ msg: -1, value: 'Could not import the people' });
        }
        if (!res?.success) {
            if (isDeadlock(res?.error)) return rolesBusy();
            throw new InternalServerErrorException({ msg: -1, value: 'Could not import the people' });
        }
        const rows: any[] = Array.isArray(res.data?.[0]) ? res.data[0] : [];
        if (!rows.length) throw new InternalServerErrorException({ msg: -1, value: 'Could not import the people' });
        refuseFunctionAnswer(rows[0]);
        const out: CaseMemberImportResultRow[] = rows.map((r) => ({
            n: r.n, e: r.e, nUserid: r.nUserid ?? null, cName: r.cName ?? null, cTeam: r.cTeam ?? null, cRole: r.cRole ?? null, cStatus: r.cStatus,
        }));
        const bReplay = rows[0].bReplay === true;
        if (!body.bDryRun && !bReplay) {
            const added = out.filter((r) => r.cStatus === 'added' && r.nUserid).map((r) => String(r.nUserid));
            if (added.length) {
                for (const user of added) this.gate.forget(user, body.nCaseid);
                void announceCaseAccessChanged(this.kafka, body.nCaseid, added);
            }
        }
        return { msg: 1, bReplay, rows: out };
    }

    /**
     * Case Users Export (owner 2026-12-10): the active members of the case with their team, role, access end and number
     * of personal permission changes (et_case_members_export), and the case time zone the access end is read in.
     * Only the seven listed fields of each row leave the server.
     */
    async exportMembers(query: CaseMembersExportReq, req?: Request): Promise<CaseMembersExportRes> {
        let res: any;
        try {
            res = await this.db.executeRef('case_members_export', { nCaseid: query.nCaseid, nMasterid: query.nMasterid, bSuper: isSuperAdminRequest(req) });
        } catch {
            throw new InternalServerErrorException({ msg: -1, value: 'Could not read the people of the case' });
        }
        if (!res?.success) throw new InternalServerErrorException({ msg: -1, value: 'Could not read the people of the case' });
        const rows: any[] = Array.isArray(res.data?.[0]) ? res.data[0] : [];
        if (rows.length) refuseFunctionAnswer(rows[0]);
        const zones = await readCaseZones(this.db, [query.nCaseid]);
        if (!zones) throw new InternalServerErrorException({ msg: -1, value: 'Could not read the case time zone' });
        const out: CaseMemberExportRow[] = rows.map((r) => ({
            cFname: r.cFname ?? null, cLname: r.cLname ?? null, cEmail: r.cEmail ?? null, cTeam: r.cTeam ?? null,
            cRole: r.cRole ?? null, dAccessEnd: r.dAccessEnd ?? null, nChanges: Number(r.nChanges ?? 0),
        }));
        return { msg: 1, cTimezone: effectiveZone(zones.get(String(query.nCaseid).toLowerCase())), rows: out };
    }


    /** Updates only the authenticated caller's User × Case preference and echoes its stored mode. */
    /**
     * People card (2026-12-11): the People page list - every member of the case with name, email, team and role, and
     * why a case admin may not change their account (super_admin, case_admin, other_cases) or null, worked out as
     * userbuilder does (owner P2 (a)). Only the lock is answered, never which other cases a person is in.
     */
    async casePeople(query: CaseMembersExportReq): Promise<{ msg: 1; rows: CasePerson[] }> {
        let res: any;
        try {
            res = await this.db.rowQuery(CASE_PEOPLE_SQL, [query.nCaseid, CASE_ADMIN_ROLE_ID]);
        } catch {
            res = null;
        }
        if (!res?.success || !Array.isArray(res.data)) {
            throw new InternalServerErrorException({ msg: -1, value: 'Could not read the people of the case' });
        }
        const text = (v: unknown) => (typeof v === 'string' ? v : null);
        return {
            msg: 1,
            rows: res.data.filter((r: any) => typeof r?.nUserid === 'string').map((r: any): CasePerson => ({
                nUserid: r.nUserid, cFname: text(r.cFname), cLname: text(r.cLname), cEmail: text(r.cEmail),
                nTeamid: text(r.nTeamid), nRoleid: text(r.nRoleid), cRole: text(r.cRole),
                cLock: accountLockOf({ isAdmin: r.isAdmin === true }, { nOther: Number(r.nOther) || 0, nHere: 1, nAdmin: r.bCaseAdmin === true ? 1 : 0 }),
            })),
        };
    }

    /**
     * Add existing user (2026-12-11): the person with this exact email, for the case admin's Add existing user. Only an
     * active account that is not in the case comes back with its id, name and email; otherwise only why (not found, two
     * accounts, inactive, already in the case), as Import tells the same case admin.
     */
    async findCaseCandidate(query: CaseMemberFindReq): Promise<{ msg: 1; cResult: CaseFindResult; row?: { nUserid: string; cFname: string | null; cLname: string | null; cEmail: string | null } }> {
        const email = typeof query.cEmail === 'string' ? query.cEmail.trim().toLowerCase() : '';
        if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
            throw new BadRequestException({ msg: -1, value: 'Type the full email address of the person.' });
        }
        let res: any;
        try {
            res = await this.db.rowQuery(CASE_FIND_SQL, [email, query.nCaseid]);
        } catch {
            res = null;
        }
        if (!res?.success || !Array.isArray(res.data)) {
            throw new InternalServerErrorException({ msg: -1, value: 'Could not look up the email address' });
        }
        const rows = res.data as any[];
        if (!rows.length) return { msg: 1, cResult: 'not_found' };
        if (rows.length > 1) return { msg: 1, cResult: 'ambiguous' };
        const r = rows[0];
        if (r.cStatus !== 'A') return { msg: 1, cResult: 'inactive' };
        if (r.bMember === true) return { msg: 1, cResult: 'member' };
        const text = (v: unknown) => (typeof v === 'string' ? v : null);
        return { msg: 1, cResult: 'found', row: { nUserid: r.nUserid, cFname: text(r.cFname), cLname: text(r.cLname), cEmail: text(r.cEmail) } };
    }

    async setUiMode(body: UiModeReq): Promise<UiModeRes> {
        const res = await this.db.executeRef('user_case_uimode_set', body);
        if (res.success) {
            return res.data[0][0];
        }
        return dbFailureReply(this.logger, 'user_case_uimode_set', 'Failed to update UI mode', res);
    }

    async getUiMode(query: UiModeQuery): Promise<UiModeRes> {
        const res = await this.db.executeRef('user_case_uimode_get', query);
        if (!res.success) return dbFailureReply(this.logger, 'user_case_uimode_get', 'Could not read the current case mode', res);
        const row = res.data[0][0];
        // Workspace card D4 (plan 2026-12-13): a stored Advanced without Use Advanced mode is told as Essential.
        if (row?.msg === 1 && row.cUIMode === 'A') {
            try {
                row.cUIMode = await effectiveCaseMode(new PgRowQuery(this.db), query.nMasterid, query.nCaseid, 'A');
            } catch (error) {
                this.logger.error(`uimode key read failed: ${(error as Error)?.message ?? error}`);
                return { msg: -1, value: 'Could not read the current case mode' };
            }
        }
        return row;
    }

    /** The caller's own highlight colour preferences for a case (the defaults with bExists false when none are stored).
     *  The database function checks case access; the caller is nMasterid, set from the JWT. */
    async getHighlightPrefs(query: HighlightPrefsQuery): Promise<HighlightPrefsRes> {
        const res = await this.db.executeRef('user_case_highlight_get', query);
        if (res.success && res.data?.[0]?.[0]) return res.data[0][0];
        return { msg: -1, value: 'Could not read the highlight preferences' };
    }

    /** Saves only the caller's own row. msg -2 = it was saved from another window since the caller read it. */
    async setHighlightPrefs(body: HighlightPrefsReq): Promise<HighlightPrefsRes> {
        const res = await this.db.executeRef('user_case_highlight_set', body);
        if (res.success && res.data?.[0]?.[0]) return res.data[0][0];
        return { msg: -1, value: 'Could not save the highlight preferences' };
    }

    async getAccessLimits(query: AccessLimitListReq): Promise<any> {
        const res = await this.db.executeRef('case_accesslimit_list', query);
        const row = res.success ? res.data?.[0]?.[0] : undefined;
        if (!row) return { msg: -1, value: 'Could not read the access limits' };
        if (Number(row.msg) === 1) {
            // Task 27 R4: the zone the FE shows the last valid day in. A failed read leaves it out (the list still answers).
            const zones = await readCaseZones(this.db, [query.nCaseid]);
            if (zones) return { ...row, cTimezone: effectiveZone(zones.get(String(query.nCaseid).toLowerCase())) };
        }
        return row;
    }

    /**
     * Sets or clears one person's access end in a case; the gate's cached verdict for them is dropped at once on success.
     * Task 27 R3: every outcome (set, clear, refusal, failure) writes one audit entry with the old and new value. The
     * audit write never throws and never changes the answer (access-limit-audit.ts).
     * Task 27 R4: a day (YYYY-MM-DD) is valid through the end of that day in the case time zone; the start of the next
     * day there (UTC) is stored. A full date-time is stored as sent (older clients).
     */
    async setAccessLimit(body: AccessLimitSetReq): Promise<any> {
        const dOld = await this.readAccessLimit(body.nCaseid, body.nUserid);
        const audit: any = { actor: body.nMasterid, nCaseid: body.nCaseid, nUserid: body.nUserid, dOld, dRequested: body.dAccessEnd };
        let params: AccessLimitSetReq = body;
        let day: { dAccessDate: string; cTimezone: string } | undefined;
        if (typeof body.dAccessEnd === 'string' && ACCESS_LIMIT_DATE_RE.test(body.dAccessEnd)) {
            const zones = await readCaseZones(this.db, [body.nCaseid]);
            if (!zones) {
                await writeAccessLimitAudit(this.eventLog, this.logger, { ...audit, dNew: dOld, cResult: 'failed', cCode: 'zone_error' });
                return { msg: -1, value: 'Could not read the case time zone' };
            }
            const zone = effectiveZone(zones.get(String(body.nCaseid).toLowerCase()));
            audit.cTimezone = zone;
            const end = startOfNextDayUtc(body.dAccessEnd, zone);
            if (!end) {
                await writeAccessLimitAudit(this.eventLog, this.logger, { ...audit, dNew: dOld, cResult: 'refused', cCode: 'invalid_date' });
                return { msg: -1, value: 'Invalid date' };
            }
            params = { ...body, dAccessEnd: end.toISOString() };
            day = { dAccessDate: body.dAccessEnd, cTimezone: zone };
        }
        const res = await this.db.executeRef('case_accesslimit_set', params);
        const row = res.success ? res.data?.[0]?.[0] : undefined;
        if (!row) {
            await writeAccessLimitAudit(this.eventLog, this.logger, { ...audit, dNew: dOld, cResult: 'failed', cCode: 'db_error' });
            return { msg: -1, value: 'Could not save the access limit' };
        }
        if (Number(row.msg) === 1) {
            this.gate.forget(body.nUserid, body.nCaseid);
            void announceCaseAccessChanged(this.kafka, body.nCaseid, [body.nUserid]);
            const dNew = 'dAccessEnd' in row ? row.dAccessEnd : body.dAccessEnd;
            await writeAccessLimitAudit(this.eventLog, this.logger, {
                ...audit, dNew, cResult: 'updated', cCode: dNew === null || dNew === undefined ? 'cleared' : 'set',
            });
            if (day) return { ...row, ...day };
        } else {
            const cCode = ACCESS_LIMIT_REFUSAL_CODES[String(row.value)] ?? 'refused';
            await writeAccessLimitAudit(this.eventLog, this.logger, { ...audit, dNew: dOld, cResult: 'refused', cCode });
        }
        return row;
    }

    /** The person's limit before a change (null = none); undefined when it could not be read. Never throws. */
    private async readAccessLimit(nCaseid: unknown, nUserid: unknown): Promise<unknown> {
        try {
            const res = await this.db.rowQuery(ACCESS_LIMIT_OLD_SQL, [nCaseid, nUserid]);
            if (!res?.success || !res.data?.[0]) return undefined;
            return res.data[0].dOld ?? null;
        } catch {
            return undefined;
        }
    }

    async deleteUser(body: UserDeleteReq, req: Request): Promise<UserDeleteRes> {
        if (!req?.['isAdmin']) {
            throw new ForbiddenException({ msg: -1, value: 'Admin rights required' });
        }
        body.permission = 'D';
        let res = await this.db.executeRef('userbuilder', body);
        if (res.success) {
            void announceCaseAccessChanged(this.kafka, null, [body.nUserid]);
            // call another service for 
            try {
                this.rds.deleteValue(`user/${body.nUserid}`);

            } catch (error) {

            }
            return res.data[0][0];
        } else {
            return dbFailureReply(this.logger, 'userbuilder', 'Failed to fetch', res)
        }
    }


    async createCaseTuples(body: any) {
        try {
            /*const res = await this.db.executeRef('case_tuples_users', body);
            if (!res.success) {
                return { msg: -1, value: 'Update failed', error: res.error };
            }

            const users = res.data[0] as Array<{ nUserid: number; nTeamid: number; nCaseid: number }>;
            if (!users?.length) {
                this.logger.warn('createCaseTuples: no rows returned from DB');
                return { msg: 0, value: 'No tuples to update' };
            }

            const caseId = users[0].nCaseid;
            const caseObj = `case:${caseId}`;

            // Build NEW desired tuples
            const userTuples = users.map((a) => ({
                user: `user:${a.nUserid}`,
                relation: 'member',
                object: `team:${a.nTeamid}`,
            }));

            const uniqueTeamIds = Array.from(new Set(users.map((u) => u.nTeamid)));
            const teamObjs = uniqueTeamIds.map((id) => `team:${id}`);

            const teamsTuples = teamObjs.map((teamKey) => ({
                user: teamKey,
                relation: 'teams',
                object: caseObj,
            }));

            const finalTuples = [...userTuples, ...teamsTuples];

            this.logger.warn(
                `Total tuples to write — users:${userTuples.length}, teams:${teamsTuples.length}, total:${finalTuples.length}`,
            );
            this.logger.verbose('All tuples (new state): ', finalTuples);

            // ----------- FULL REPLACE -----------
            // 1) Read existing tuples to delete:
            //    a) all team->case "teams" tuples for this case
            //    b) all user->team "member" tuples for each team involved
            const [existingTeamsToCase, existingUserMembersPerTeam] = await Promise.all([
                this.openFgaService.readAllTuples({ object: caseObj, relation: 'teams' }),
                Promise.all(teamObjs.map((obj) => this.openFgaService.readAllTuples({ object: obj, relation: 'member' }))),
            ]);

            const existingUserMembers = existingUserMembersPerTeam.flat();

            const toDelete = [...existingTeamsToCase, ...existingUserMembers];

            this.logger.warn(
                `Deleting old tuples — team->case:${existingTeamsToCase.length}, user->team:${existingUserMembers.length}, total deletes:${toDelete.length}`,
            );

            // 2) Delete old tuples (no-op if none)
            if (toDelete.length) {
                await this.openFgaService.deleteTuplesSafe(toDelete);
            }

            // 3) Write new tuples (skips existing inside writeTuplesSafe)
            const status: any = await this.openFgaService.writeTuplesSafe(finalTuples);

            return {
                msg: 1,
                status: { deleted: toDelete.length, wrote: Array.isArray(status?.wrote) ? status.wrote.length : finalTuples.length },
                value: 'Replaced tuples',
            };*/
        } catch (error) {
            this.logger.error('createCaseTuples failed', error);
            return { msg: -1, value: 'Update failed', error };
        }
    }



}
