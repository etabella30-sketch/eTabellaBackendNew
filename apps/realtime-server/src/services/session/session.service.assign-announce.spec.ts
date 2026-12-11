import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import { SessionService } from './session.service';

/*
 * Task 24: session/assign (et_realtime_assignment) can REMOVE people from a session. After a successful write the
 * open sockets are re-checked: CASE-ACCESS-CHANGED for everyone (the SP does not say who was removed), consumed by this
 * server's own gateway and by socket-app. A failed write announces nothing; a Kafka failure never fails the request.
 */

const SES = '33333333-3333-4333-8333-333333333333';
const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

function build(ok: boolean, kafka?: any) {
  const db = { executeRef: jest.fn(async () => (ok ? { success: true, data: [[{ msg: 1, nSesid: SES, nCaseid: CASE }]] } : { success: false, error: 'x' })) };
  const args: any[] = new Array(13).fill(undefined); // the 13 parameters before the Kafka sender
  args[0] = db;
  args[4] = { cancelJob: jest.fn(), scheduleTask: jest.fn() };
  const svc: SessionService = new (SessionService as any)(...args, kafka);
  jest.spyOn(svc, 'sessionSchedular').mockImplementation(() => undefined);
  return { svc, db };
}

beforeAll(() => jest.spyOn(console, 'log').mockImplementation(() => { }));
afterAll(() => jest.restoreAllMocks());

describe('session/assign announces CASE-ACCESS-CHANGED (Task 24)', () => {
  it('after a successful write: one message, the case, everyone', async () => {
    const kafka = { sendMessage: jest.fn().mockResolvedValue(true) };
    const { svc } = build(true, kafka);
    await expect(svc.assignMent({ nSesid: SES, jUserid: '[]' } as any)).resolves.toEqual([{ msg: 1, nSesid: SES, nCaseid: CASE }]);
    expect(kafka.sendMessage).toHaveBeenCalledTimes(1);
    expect(kafka.sendMessage).toHaveBeenCalledWith(CASE_ACCESS_CHANGED_TOPIC, { nCaseid: CASE, userIds: [] });
  });

  it('a failed write announces nothing', async () => {
    const kafka = { sendMessage: jest.fn() };
    const { svc } = build(false, kafka);
    await expect(svc.assignMent({ nSesid: SES } as any)).resolves.toMatchObject({ msg: -1 });
    expect(kafka.sendMessage).not.toHaveBeenCalled();
  });

  it('Kafka down or absent: the request still answers as before', async () => {
    const { svc } = build(true, { sendMessage: jest.fn().mockRejectedValue(new Error('broker down')) });
    await expect(svc.assignMent({ nSesid: SES } as any)).resolves.toEqual([{ msg: 1, nSesid: SES, nCaseid: CASE }]);
    const { svc: without } = build(true, undefined);
    await expect(without.assignMent({ nSesid: SES } as any)).resolves.toEqual([{ msg: 1, nSesid: SES, nCaseid: CASE }]);
  });
});
