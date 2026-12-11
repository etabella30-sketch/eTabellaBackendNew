import { CaseAccessGateService } from '@app/global/case-access';
import { BuiltInstance, buildInRootModule, stubToken } from '@app/global/testing/root-module-graph';
import { CoreapiModule } from './coreapi.module';
import { CaseTeamDocLinkService } from './services/doclink/case-team-doclink.service';
import { FactService } from './services/fact/fact.service';
import { DraftRecoveryService } from './services/draft-recovery/draft-recovery.service';
import { BundleCreationService } from './services/bundle/bundle-creation.service';

/*
 * Task 20 fix round 3b (review M3): coreapi FactService (fact/factlinks, factcontact, factshared, facttask) takes
 * CaseAccessGateService with @Optional() (05a46609), so a module graph that lost CaseAccessModule would still boot and
 * the access limit would then answer 503 to members while CASE_ACCESS_ENFORCE is on. This spec builds CoreapiModule's
 * REAL DI graph with Nest's scanner and injector (root-module-graph.ts: no provider but these three is created, nothing
 * is connected) and checks that each instance the app builds receives the one CaseAccessGateService of the global
 * CaseAccessModule. coreapi's CaseTeamDocLinkService (doclink/docdetail, docshared; gate not optional) is checked too.
 * realtime-server.module.gate-wiring.spec.ts holds the control graph that shows the check fails without the gate.
 */

describe('CoreapiModule DI graph: the team-read services receive CaseAccessGateService (Task 20 fix round 3b, M3)', () => {
  let built: Map<Function, BuiltInstance<any>[]>;
  beforeAll(async () => {
    built = await buildInRootModule(CoreapiModule, [CaseAccessGateService, FactService, CaseTeamDocLinkService, DraftRecoveryService, BundleCreationService]);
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

  it('every FactService the app builds receives that gate: defined, never a stand-in', () => {
    const facts = built.get(FactService)!;
    expect(facts.map((f) => f.module)).toEqual(['IndividualModule']);
    for (const { instance } of facts) {
      expect(instance).toBeInstanceOf(FactService);
      expect(instance.gate).toBeDefined();
      expect(stubToken(instance.gate)).toBeUndefined();
      expect(instance.gate).toBe(theGate());
    }
  });

  it('CaseTeamDocLinkService (IndividualModule\'s DOCLINK_OPS in DocLinkHttpModule) receives that gate', () => {
    const docLinks = built.get(CaseTeamDocLinkService)!;
    expect(docLinks.map((d) => d.module)).toEqual(['DocLinkHttpModule']);
    const [{ instance }] = docLinks;
    expect(instance).toBeInstanceOf(CaseTeamDocLinkService);
    expect(instance.gate).toBe(theGate());
  });

  // Task 26 (class A): DraftRecoveryService (POST / GET draft-recovery/keys) runs the access limit with an @Optional() gate.
  it('DraftRecoveryService receives that gate (Task 26)', () => {
    const drafts = built.get(DraftRecoveryService)!;
    expect(drafts).toHaveLength(1);
    expect(drafts[0].instance).toBeInstanceOf(DraftRecoveryService);
    expect(stubToken(drafts[0].instance.gate)).toBeUndefined();
    expect(drafts[0].instance.gate).toBe(theGate());
  });
  // Task 26 (C1 writes): BundleCreationService (DELETE bundles/saved-search) runs the team rule with an @Optional() gate.
  it('every BundleCreationService the app builds receives that gate (Task 26)', () => {
    const services = built.get(BundleCreationService)!;
    expect(services.length).toBeGreaterThan(0);
    for (const { instance } of services) {
      expect(instance).toBeInstanceOf(BundleCreationService);
      expect(stubToken((instance as any).gate)).toBeUndefined();
      expect((instance as any).gate).toBe(theGate());
    }
  });
});
