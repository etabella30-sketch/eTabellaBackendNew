import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { assertUploadWithinLimit } from './upload-access';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const DOC = 'aaaaaaaa-0000-4000-8000-000000000003';
const ENDED = { message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE };

const dbWith = (isAdmin: boolean) => ({ rowQuery: jest.fn(async () => ({ success: true, data: [{ bAdmin: isAdmin }] })) });
const gateAnswering = (verdict: any) => ({ check: jest.fn(async () => verdict) });

describe('upload access limit helper', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
    afterAll(() => jest.restoreAllMocks());
    beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
    afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

    it('asks the gate about the case, or about the document when only a document is named', async () => {
        const gate = gateAnswering({ kind: 'pass' });
        await assertUploadWithinLimit(gate as any, dbWith(false) as any, USER, { nCaseid: CASE });
        expect(gate.check).toHaveBeenLastCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }]);
        await assertUploadWithinLimit(gate as any, dbWith(false) as any, USER, { nBundledetailid: DOC });
        expect(gate.check).toHaveBeenLastCalledWith({ userId: USER, isAdmin: false }, [{ nBundledetailid: DOC }]);
    });
    it('an ended caller is refused with the 403 body; an admin passes', async () => {
        const err: any = await assertUploadWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false) as any, USER, { nCaseid: CASE }).catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual(ENDED);
        await expect(assertUploadWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(true) as any, USER, { nCaseid: CASE })).resolves.toBeUndefined();
    });
    it('a failed check is a 503', async () => {
        const err: any = await assertUploadWithinLimit(gateAnswering({ kind: 'unavailable' }) as any, dbWith(false) as any, USER, { nCaseid: CASE }).catch((e) => e);
        expect(err).toBeInstanceOf(ServiceUnavailableException);
        expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
    });
    it('does nothing while the switch is off', async () => {
        delete process.env.CASE_ACCESS_ENFORCE;
        const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
        await expect(assertUploadWithinLimit(gate as any, dbWith(false) as any, USER, { nCaseid: CASE })).resolves.toBeUndefined();
        expect(gate.check).not.toHaveBeenCalled();
    });
});
