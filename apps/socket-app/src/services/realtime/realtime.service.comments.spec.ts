import { CASE_OBJECTS_ACCESS_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { FACT_VIEW_SQL } from '../../events/socket-room-access';
import { RealtimeService, userRoomsFor } from './realtime.service';

const FACT = '5d0c5b2e-2b9e-4c7e-8f0a-1a2b3c4d5e6f';
const OWNER = '043c3b64-0e14-494d-af52-eeff4cc407f5';
const KHENT = '9d1f5f0a-52c1-4c3c-9d0e-6f6f0a1b2c3d';
const INDER = '7a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d';

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

type Standing = { view?: boolean; bMember?: boolean; bEnded?: boolean; bOwnerAssigned?: boolean; fail?: boolean };

/** socket-app's DbService for the FACT read rule (Task 24 fix round 1, C1): every person a viewing active member unless named. */
function fakeDb(people: Record<string, Standing> = {}) {
    const who = (u: string): Standing => people[u] ?? { view: true, bMember: true };
    return {
        rowQuery: jest.fn(async (sql: string, params: any[]) => {
            if (sql === FACT_VIEW_SQL) {
                const p = who(params[1]);
                if (p.fail) return { success: false, error: 'db down' };
                return { success: true, data: p.view === false ? [] : [{}] };
            }
            if (sql === CASE_OBJECTS_ACCESS_SQL.fact) {
                const p = who(params[0]);
                if (p.fail) return { success: false, error: 'db down' };
                return { success: true, data: [{ nRefid: params[1][0], nCaseid: CASE, bAdmin: false, bMember: p.bMember === true, bEnded: p.bEnded === true }] };
            }
            if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) return { success: true, data: [{ nCaseid: CASE, bOwnerAssigned: who(params[0]).bOwnerAssigned === true }] };
            return { success: false, error: 'unexpected query' };
        }),
    };
}

/** A server whose adapter has these rooms joined; `to()` records the rooms it is asked for. */
function fakeServer(rooms: string[]) {
    const emitted: Array<{ rooms: string | string[]; event: string; payload: any }> = [];
    const server = {
        sockets: { adapter: { rooms: new Map(rooms.map(room => [room, new Set(['sock'])])) } },
        to: jest.fn((target: string | string[]) => ({ emit: (event: string, payload: any) => emitted.push({ rooms: target, event, payload }) })),
    };
    return { server, emitted };
}

describe('userRoomsFor', () => {
    it("finds each recipient's joined U room, whatever case the token wrote the id in", () => {
        const { server } = fakeServer([`U${OWNER}`, `U${INDER.toUpperCase()}`, `FACT_${FACT}`, `U${KHENT}`]);
        expect(userRoomsFor(server as any, [OWNER, INDER, 'nobody-here'])).toEqual([`U${OWNER}`, `U${INDER.toUpperCase()}`]);
    });

    it('answers no rooms for no recipients, garbage, or no adapter', () => {
        const { server } = fakeServer([`U${OWNER}`]);
        expect(userRoomsFor(server as any, undefined)).toEqual([]);
        expect(userRoomsFor(server as any, [])).toEqual([]);
        expect(userRoomsFor(server as any, [42, '', null])).toEqual([]);
        expect(userRoomsFor(undefined, [OWNER])).toEqual([]);
    });
});

describe('RealtimeService.emitCommentMsg', () => {
    // A viewer with no comment thread open never heard of a new comment: it went
    // to the fact's room only. It now also reaches each named viewer's own room,
    // in one emit, so a socket in both rooms hears it once.
    it("sends one message to the fact's room and to each recipient's own room", async () => {
        const { server, emitted } = fakeServer([`U${OWNER}`, `U${KHENT}`, `FACT_${FACT}`]);
        const service = new RealtimeService({} as any, fakeDb() as any);
        service.setServer(server as any);
        const message = { type: 'FACT-MESSAGE', nFSid: FACT, nCid: 'c-new', nUserid: KHENT, recipients: [OWNER, INDER] };

        await service.emitCommentMsg(message);

        expect(emitted).toEqual([{ rooms: [`FACT_${FACT}`, `U${OWNER}`], event: 'factsheet-comments', payload: message }]);
    });

    it('keeps working for an older coreapi that names no recipients', async () => {
        const { server, emitted } = fakeServer([`U${OWNER}`]);
        const service = new RealtimeService({} as any, fakeDb() as any);
        service.setServer(server as any);

        await service.emitCommentMsg({ nFSid: FACT, nCid: 'c-old' });

        expect(emitted).toEqual([{ rooms: [`FACT_${FACT}`], event: 'factsheet-comments', payload: { nFSid: FACT, nCid: 'c-old' } }]);
    });
});

describe('RealtimeService.emitCommentMsg: U rooms only for people the FACT read rule admits (Task 24 fix round 1, C1)', () => {
    const NEVER = '88888888-8888-4888-8888-888888888888';
    const ENDED = '99999999-9999-4999-8999-999999999999';
    const OWN = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const ALL = [OWNER, KHENT, INDER, NEVER, ENDED, OWN];
    const people: Record<string, Standing> = {
        [INDER]: { view: true, bMember: false },           // inactive member
        [NEVER]: { view: true },                           // FMShared recipient, never on the team
        [ENDED]: { view: true, bMember: true, bEnded: true },
        [OWN]: { view: true, bOwnerAssigned: true },       // the owner, session-assigned, no team row
    };

    async function send(on: boolean | 'unset', db: any) {
        const prev = process.env.CASE_ACCESS_ENFORCE;
        if (on === 'unset') delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = on ? 'true' : 'false';
        try {
            const { server, emitted } = fakeServer([...ALL.map(u => `U${u}`), `FACT_${FACT}`]);
            const service = new RealtimeService({} as any, db);
            service.setServer(server as any);
            await service.emitCommentMsg({ nFSid: FACT, nCid: 'c', cMsg: 'text', recipients: ALL });
            return emitted;
        } finally {
            if (prev === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = prev;
        }
    }

    it('switch on: no U room for the inactive member, the never-member recipient or the ended person; the active members and the own-work owner get it', async () => {
        const emitted = await send(true, fakeDb(people));
        expect(emitted).toHaveLength(1);
        expect(emitted[0].rooms).toEqual([`FACT_${FACT}`, `U${OWNER}`, `U${KHENT}`, `U${OWN}`]);
    });

    it('switch off: the ended person still gets it (the access limit follows the switch)', async () => {
        const emitted = await send(false, fakeDb(people));
        expect(emitted[0].rooms).toEqual([`FACT_${FACT}`, `U${OWNER}`, `U${KHENT}`, `U${ENDED}`, `U${OWN}`]);
    });

    it("a lookup failure: nobody beyond the already-confirmed set; the fact's room still hears it", async () => {
        const emitted = await send(true, fakeDb({ ...people, [KHENT]: { fail: true } }));
        expect(emitted[0].rooms).toEqual([`FACT_${FACT}`, `U${OWNER}`, `U${OWN}`]);
    });

    it('no database at all: the fact room only (fail closed)', async () => {
        const emitted = await send(true, undefined);
        expect(emitted[0].rooms).toEqual([`FACT_${FACT}`]);
    });
});
