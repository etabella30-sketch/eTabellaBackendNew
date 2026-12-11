import { HttpException, HttpStatus } from '@nestjs/common';
import { IssueController, SETDEFAULT_RETIRED } from './issue.controller';

// Finding S2 (Reader card, owner 2026-12-11: retire it), the older realtime app: issue/setdefault ran the Mark update
// procedure (et_realtime_handle_issue_detail 'U') with a body that names no Mark. It now answers 410 and calls nothing.
describe('realtime app: issue/setdefault is retired (finding S2)', () => {
  it('throws 410 with the fixed sentence and never calls the issue service', async () => {
    const issu = { updateIssueDetail: jest.fn(), updateSessionDetail: jest.fn() };
    const controller = Object.assign(Object.create(IssueController.prototype), { issu }) as IssueController;

    let thrown: unknown;
    try {
      await controller.serverBuilder({ nSesid: 'a', nUserid: 'b', nLID: 'c', jDefault: '[]', cFlag: 'I' } as any);
    } catch (error) {
      thrown = error;
    }

    expect(thrown).toBeInstanceOf(HttpException);
    expect((thrown as HttpException).getStatus()).toBe(HttpStatus.GONE);
    expect((thrown as HttpException).getResponse()).toEqual(expect.objectContaining({ msg: -1, value: SETDEFAULT_RETIRED, message: SETDEFAULT_RETIRED }));
    expect(issu.updateIssueDetail).not.toHaveBeenCalled();
    expect(issu.updateSessionDetail).not.toHaveBeenCalled();
  });
});
