import { matchReaderRoute } from '@app/global/utility/module-permission/reader-card-plans';
import {
    PresRoute, presContactWrite, presIds, presPlan, presRead, presRoleOrgCreate,
} from '@app/global/utility/module-permission/presentation-card-check';
import { PRES } from '@app/global/utility/module-permission/presentation-keys';

export type { PresPlan, PresPlanResult, PresRefKind, PresRoute } from '@app/global/utility/module-permission/presentation-card-check';

/**
 * Presentation card (front-end plan 2026-12-13-presentation-card, owner D1 (a)): the coreapi participant routes and the
 * keys each asks. The reads ask View participants (CT, switch rule); a participant write asks the key of its
 * permission ('N' add, 'D' delete, anything else edit), each also behind CT; a role or organisation create asks Create
 * role or organisation. An edit or delete is asked in the stored contact's case. Open Master Index as presenter and
 * Export participants have no route (screen-only).
 */
const P = PRES;
const read = (path: string): PresRoute => ({ method: 'GET', path, base: P.VIEW, plan: presRead });
const roleOrg = (path: string): PresRoute => ({ method: 'POST', path, base: P.CREATE_ROLE_ORG, plan: presRoleOrgCreate });

export const PRESENTATION_CORE_ROUTES: readonly PresRoute[] = Object.freeze([
    // Participant reads (ContactController, WorkspaceController).
    read('contact/getcontactlist'),
    read('contact/getcontactdetail'),
    read('contact/contactfiles'),
    read('contact/getcompanylist'),
    read('contact/getcontactrole'),
    read('contact/getcontact/caseroles'),
    read('contact/getcontact/companylist'),
    read('contact/mentiontag/exists'),
    read('workspace/contacts'),
    read('workspace/participants/list'),
    read('workspace/participants/companies'),
    read('workspace/participants/factlinks'),
    // Participant writes.
    { method: 'POST', path: 'contact/case/contactbuilder', base: P.ADD, plan: presContactWrite },
    { method: 'POST', path: 'contact/contactbuilder', base: P.ADD, plan: presContactWrite },
    {
        // et_contactbuilder deletes by nContactid alone ('E' overwrites): the stored contact's case.
        method: 'POST', path: 'contact/contactdelete', base: P.DELETE,
        plan: (s) => presPlan([s['permission'] === 'E' ? P.EDIT : P.DELETE], [s['nCaseid']], [{ kind: 'contact', ids: presIds(s['nContactid']) }]),
    },
    // Role and organisation creates.
    roleOrg('contact/casecontact/rolebuilder'),
    roleOrg('contact/contactrolebuilder'),
    roleOrg('contact/companybuilder'),
] as PresRoute[]);

/** The card route of a coreapi request, or undefined. */
export const presentationCoreRouteOf = (method: string, url: string): PresRoute | undefined =>
    matchReaderRoute(PRESENTATION_CORE_ROUTES, method, url);
