import { ConfigService } from '@nestjs/config';
import { Injector } from '@nestjs/core/injector/injector';
import { CaseAccessGateService } from '@app/global/case-access';
import { buildInRootModule, stubToken } from '@app/global/testing/root-module-graph';
import { BatchfileModule } from '../../batchfile.module';
import { IndexModule } from '../../../../indexapi/src/indexapi.module';
import { BatchService } from './batch.service';

/*
 * Task 26 (class A): BatchService (batch/download, batch/uploadedfilecols) takes CaseAccessGateService with @Optional(),
 * so a graph that lost CaseAccessModule would still boot and the access limit would answer 503 to members while
 * CASE_ACCESS_ENFORCE is on. Build both apps that mount BatchModule (batchfile, indexapi) with Nest's real scanner and
 * injector (root-module-graph.ts: only these classes are created, nothing is connected) and check every BatchService
 * receives the app's one CaseAccessGateService.
 * BatchService reads ConfigService in a field initializer, so the ConfigService stand-in handed to its constructor (and
 * only that one) answers get(); every other argument, the gate included, is exactly what Nest resolved.
 */

const instantiate = Injector.prototype.instantiateClass;
beforeAll(() => {
  jest.spyOn(Injector.prototype, 'instantiateClass').mockImplementation(function (this: Injector, instances: unknown[], wrapper: any, ...rest: any[]) {
    const args = wrapper?.metatype === BatchService
      ? instances.map((arg) => (stubToken(arg) === ConfigService ? { get: () => '' } : arg))
      : instances;
    return (instantiate as any).call(this, args, wrapper, ...rest);
  } as any);
});
afterAll(() => jest.restoreAllMocks());

describe.each([
  ['BatchfileModule', BatchfileModule],
  ['IndexModule', IndexModule],
])('%s DI graph: BatchService receives CaseAccessGateService (Task 26)', (_name, root) => {
  it('every BatchService gets the one gate of the global CaseAccessModule, never a stand-in', async () => {
    const built = await buildInRootModule(root, [CaseAccessGateService, BatchService]);
    const gates = built.get(CaseAccessGateService)!;
    expect(gates.map((g) => g.module)).toEqual(['CaseAccessModule']);
    const services = built.get(BatchService)!;
    expect(services.length).toBeGreaterThan(0);
    for (const { instance } of services) {
      expect(instance).toBeInstanceOf(BatchService);
      expect(stubToken((instance as any).gate)).toBeUndefined();
      expect((instance as any).gate).toBe(gates[0].instance);
    }
  }, 120_000);
});
