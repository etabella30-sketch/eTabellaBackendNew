import * as fs from 'fs';
import * as path from 'path';
import { dbWordsIn, pgError } from '@app/global/utility/db-failure-reply.testing';
import { SessionService } from './session/session.service';
import { TranscriptService } from './transcript/transcript.service';

/*
 * Realtime card R2 (front-end plan 2026-12-13-realtime-card, owner D7 (a)): realtime-server's session and transcript
 * answers sent a failed database call back as `error` (res.error = the pg DatabaseError: the SQL inside the procedure,
 * function and line, table / constraint names, values; or a thrown error's message). As Workspace card W4: the failure
 * is logged server side and the reply is { msg: -1, value } (a rule refusal of @app/permissions keeps its own words).
 */

const ANY = '11111111-1111-4111-8111-111111111111';
const body = { nSesid: ANY, nCaseid: ANY, nUserid: ANY, nMasterid: ANY, cTransid: ANY, nThemeid: ANY };

/**
 * How a call fails. DbService.executeRef / rowQuery never throw: they answer { success: false, error: error.message }
 * ('text', the pg message: table and constraint names). 'object' = a whole pg error as `error`; 'thrown' = an error a
 * catch block receives (the transcript service wraps its calls in try / catch).
 */
type Failure = 'text' | 'object' | 'thrown';
function failingDb(kind: Failure) {
    const fail = async () => {
        if (kind === 'thrown') throw pgError();
        return { success: false, error: kind === 'text' ? pgError().message : pgError() };
    };
    return { executeRef: jest.fn(fail), rowQuery: jest.fn(fail) };
}

function sessionService(kind: Failure) {
    const db = failingDb(kind);
    const config = { get: () => undefined };
    const svc: any = new (SessionService as any)(db, {}, {}, {}, {}, {}, {}, config, {}, {}, {}, {});
    return { svc, db };
}

function transcriptService(kind: Failure) {
    const db = failingDb(kind);
    const log = { info: jest.fn(), error: jest.fn(), debug: jest.fn(), warn: jest.fn() };
    const svc: any = new (TranscriptService as any)({ get: () => undefined }, db, log, {});
    return { svc, db };
}

/** The methods that read or write through a procedure and answer the caller with the result. */
const SESSION_METHODS = [
    'getSessions', 'getSessiondata', 'getSessiondataV2', 'getSessionByCaseId', 'getlivesessionbycaseid', 'getAssignedusers',
    'sessionBuilder', 'sessionDelete', 'getServers', 'serverBuilder', 'postCreateUsers', 'getTeamusers', 'getSearchUsers',
    'getTodaySessions', 'getTodayServers', 'insertConnectivityLog', 'deleteConnectivityLog', 'checkrunningSessions',
    'getConnectivityLog', 'getCaseList', 'getTranscriptfiles', 'caseDetail', 'sectionDetail', 'bundleDetail',
    'getDocInfobyTab', 'getallusers', 'getRtsessions', 'getRTSessionUsers', 'getRTlogs', 'getFiledata', 'getDocinfo',
    'getActiveSession', 'getActiveSessionDetail',
];
const TRANSCRIPT_METHODS = [
    'transcriptbuilder', 'themebuilder', 'getTranscripts', 'gettranscriptDetail', 'getTheme', 'getThemeDetail',
    'case_combo', 'sessionCombo',
];

beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => { });
    jest.spyOn(console, 'error').mockImplementation(() => { });
    jest.spyOn(require('@nestjs/common').Logger.prototype, 'error').mockImplementation(() => { });
});
afterAll(() => jest.restoreAllMocks());

/** The reply, or what was thrown (realtime-server's HttpErrorFilter would send a thrown error's message: finding R3). */
async function replyOf(call: () => Promise<unknown>): Promise<unknown> {
    try {
        return await call();
    } catch (error) {
        return { thrown: (error as Error)?.message ?? String(error) };
    }
}

describe('realtime-server session answers: a failed database call (R2)', () => {
    for (const kind of ['text', 'object'] as Failure[]) {
        it.each(SESSION_METHODS)(`%s: no database words in the reply (${kind})`, async (method) => {
            const { svc, db } = sessionService(kind);
            const reply = await replyOf(() => svc[method]({ ...body }));
            expect(db.executeRef.mock.calls.length + db.rowQuery.mock.calls.length).toBeGreaterThan(0);
            expect(dbWordsIn(reply)).toEqual([]);
            if (reply && typeof reply === 'object' && !('thrown' in reply)) {
                const first = Array.isArray(reply) ? reply[0] : reply;
                expect(first).toEqual(expect.objectContaining({ msg: -1 }));
            }
        });
    }
});

describe('realtime-server transcript answers: a failed database call (R2)', () => {
    for (const kind of ['text', 'thrown'] as Failure[]) {
        it.each(TRANSCRIPT_METHODS)(`%s: no database words in the reply (${kind})`, async (method) => {
            const { svc, db } = transcriptService(kind);
            const reply = await replyOf(() => svc[method]({ ...body }));
            expect(db.executeRef).toHaveBeenCalled();
            expect(reply).toEqual({ msg: -1, value: expect.any(String) });
            expect(dbWordsIn(reply)).toEqual([]);
        });
    }
});

describe('realtime-server session and transcript services: no reply carries a raw error (source guard)', () => {
    const files = ['session/session.service.ts', 'transcript/transcript.service.ts'];
    /** `error: res.error` (any `<name>.error`), `error: error.message` (any `<name>.message`), `error: error`, `error: err`. */
    const RAW = /\berror:\s*(?:[A-Za-z_$][\w$]*\.(?:error|message)|error|err)\s*[,})]/;
    it.each(files)('%s', (file) => {
        const text = fs.readFileSync(path.join(__dirname, file), 'utf8');
        const found = text.split(/\r?\n/).map((l, i) => `${i + 1}: ${l.trim()}`).filter((l) => RAW.test(l) && !/^\d+: \/\//.test(l));
        expect(found).toEqual([]);
    });
});
