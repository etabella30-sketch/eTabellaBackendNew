import { CaseAccessGateService } from '@app/global/case-access';
import { BuiltInstance, buildInRootModule, stubToken } from '@app/global/testing/root-module-graph';
import { TranscriptModule } from './modules/transcript/transcript.module';
import { RealtimeServerModule } from './realtime-server.module';
import { CaseTeamDocLinkService } from './services/doclink/case-team-doclink.service';
import { CaseTeamFactsheetService } from './services/factsheet/case-team-factsheet.service';
import { FactService } from './services/fact/fact.service';

/*
 * Task 20 fix round 3b (review M3): FactService (fact/detail) and CaseTeamDocLinkService (doclink/docdetail,
 * doclink/docshared) take CaseAccessGateService with @Optional() (05a46609), so a module graph that lost the global
 * CaseAccessModule would still boot and the access limit would then answer 503 to members while CASE_ACCESS_ENFORCE is
 * on. This spec builds RealtimeServerModule's REAL DI graph with Nest's scanner and injector (root-module-graph.ts: no
 * provider but these three is created, nothing is connected) and checks that each instance the app builds receives the
 * one CaseAccessGateService of the global CaseAccessModule. The control graph (TranscriptModule alone, no
 * CaseAccessModule) shows the check fails when the gate is missing.
 */

describe('RealtimeServerModule DI graph: the B2 team-read services receive CaseAccessGateService (Task 20 fix round 3b, M3)', () => {
  let built: Map<Function, BuiltInstance<any>[]>;
  beforeAll(async () => {
    built = await buildInRootModule(RealtimeServerModule, [CaseAccessGateService, FactService, CaseTeamDocLinkService, CaseTeamFactsheetService]);
  }, 120_000);

  const theGate = () => {
    const gates = built.get(CaseAccessGateService)!;
    expect(gates).toHaveLength(1);
    return gates[0].instance;
  };

  it('the global CaseAccessModule provides the one CaseAccessGateService of the app', () => {
    expect(built.get(CaseAccessGateService)!.map((g) => g.module)).toEqual(['CaseAccessModule']);
    expect(theGate()).toBeInstanceOf(CaseAccessGateService);
  });

  it('every FactService the app builds (root module and TranscriptModule) receives that gate: defined, never a stand-in', () => {
    const facts = built.get(FactService)!;
    expect(facts.map((f) => f.module).sort()).toEqual(['RealtimeServerModule', 'TranscriptModule']);
    for (const { instance } of facts) {
      expect(instance).toBeInstanceOf(FactService);
      expect(instance.gate).toBeDefined();
      expect(stubToken(instance.gate)).toBeUndefined();
      expect(instance.gate).toBe(theGate());
    }
  });

  it('CaseTeamDocLinkService (TranscriptModule\'s DOCLINK_OPS in DocLinkHttpModule) receives that gate', () => {
    const docLinks = built.get(CaseTeamDocLinkService)!;
    expect(docLinks.map((d) => d.module)).toEqual(['DocLinkHttpModule']);
    const [{ instance }] = docLinks;
    expect(instance).toBeInstanceOf(CaseTeamDocLinkService);
    expect(instance.gate).toBeDefined();
    expect(instance.gate).toBe(theGate());
  });

  // Task 26 (C1 reads): factsheet/* reads go through CaseTeamFactsheetService (TranscriptModule's FACTSHEET_OPS).
  it('CaseTeamFactsheetService (FACTSHEET_OPS of TranscriptModule, in FactsheetRealtimeHttpModule) receives that gate', () => {
    const sheets = built.get(CaseTeamFactsheetService)!;
    expect(sheets.map((d) => d.module)).toEqual(['FactsheetRealtimeHttpModule']);
    const [{ instance }] = sheets;
    expect(instance).toBeInstanceOf(CaseTeamFactsheetService);
    expect(stubToken((instance as any).gate)).toBeUndefined();
    expect((instance as any).gate).toBe(theGate());
  });

  // (CaseTeamDocLinkService is left out of the control: without the app's global kernel ports TranscriptModule alone
  // cannot build it at all, Nest refuses its SP_EXECUTOR, as a boot would.)
  it('control: a graph without CaseAccessModule (TranscriptModule alone) leaves the gate undefined, so the checks above can fail', async () => {
    const alone = await buildInRootModule(TranscriptModule, [CaseAccessGateService, FactService]);
    expect(alone.get(CaseAccessGateService)).toEqual([]);
    const facts = alone.get(FactService)!;
    expect(facts.map((f) => f.module)).toEqual(['TranscriptModule']);
    expect(facts[0].instance).toBeInstanceOf(FactService);
    expect(facts[0].instance.gate).toBeUndefined();
  }, 120_000);
});
