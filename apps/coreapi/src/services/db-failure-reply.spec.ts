import { dbFailureReply } from './db-failure-reply';
import { dbWordsIn, pgError } from './db-failure-reply.testing';

describe('dbFailureReply (Workspace card W4): a failed database call answers without the database\'s words', () => {
    const logger = () => ({ error: jest.fn() });

    it('a pg error object: { msg -1, value } only; the code, message and where go to the server log', () => {
        const log = logger();
        const reply = dbFailureReply(log, 'task_insert', 'Failed ', { success: false, error: pgError() });
        expect(reply).toEqual({ msg: -1, value: 'Failed ' });
        expect(dbWordsIn(reply)).toEqual([]);
        expect(log.error).toHaveBeenCalledTimes(1);
        const line = log.error.mock.calls[0][0] as string;
        expect(line).toContain('task_insert failed');
        expect(line).toContain('23503');
        expect(line).toContain('et_task_insert_assign_v2');
        expect(line).not.toContain('secret_view');
    });

    it('an error text (rowQuery\'s error.message, a connection failure) is dropped the same way', () => {
        const log = logger();
        const reply = dbFailureReply(log, 'user_case_uimode_get', 'Could not read the current case mode', { success: false, error: 'connect ECONNREFUSED 10.0.0.9:5432' });
        expect(reply).toEqual({ msg: -1, value: 'Could not read the current case mode' });
        expect(dbWordsIn(reply)).toEqual([]);
        expect(log.error.mock.calls[0][0]).toContain('ECONNREFUSED');
    });

    it('a thrown error (a catch block) and a missing answer are dropped and logged', () => {
        const log = logger();
        expect(dbFailureReply(log, 'userbuilder', 'Creation failed', pgError())).toEqual({ msg: -1, value: 'Creation failed' });
        expect(dbFailureReply(log, 'teambuilder', 'Creation failed', undefined)).toEqual({ msg: -1, value: 'Creation failed' });
        expect(dbFailureReply(log, 'task_delete', 'Failed ', { success: true, data: undefined })).toEqual({ msg: -1, value: 'Failed ' });
        expect(log.error).toHaveBeenCalledTimes(3);
        expect(log.error.mock.calls[0][0]).toContain('23503');
    });

    it('a refusal of an @app/permissions rule keeps its own words (executeRef { error, code }), and is not logged as a failure', () => {
        const log = logger();
        const refusal = { success: false, error: 'Advanced records are view-only in Essential for this case. Switch to Advanced to modify them.', code: 'forbidden' };
        expect(dbFailureReply(log, 'task_insert', 'Failed ', refusal)).toEqual({ msg: -1, value: 'Failed ', error: refusal.error });
        expect(log.error).not.toHaveBeenCalled();
    });

    it('a pg error object is never taken for a rule refusal, even though it has a code', () => {
        const log = logger();
        const reply = dbFailureReply(log, 'task_insert', 'Failed ', { success: false, error: pgError(), code: '23503' });
        expect(reply).toEqual({ msg: -1, value: 'Failed ' });
    });
});
