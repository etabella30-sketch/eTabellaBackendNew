import { DocumentsService, DOCUMENTS_OPTIONS, DocumentsOptions } from '../documents.service';
import { DocumentsHttpModule } from './documents.http.module';

/*
 * The host's options reach the live executor unchanged: the access gate switch as before, and (signed-doc-links plan,
 * Phase 2) the link signer the host built from DOC_SIGNED_URLS. A host that passes no signer (the venue box relay,
 * or the switch off) gets none.
 */

function optionsOf(module: ReturnType<typeof DocumentsHttpModule.register>): DocumentsOptions {
  const provider = (module.providers ?? []).find((p) => typeof p === 'object' && 'provide' in p && p.provide === DOCUMENTS_OPTIONS) as { useValue: DocumentsOptions };
  return provider.useValue;
}

describe('DocumentsHttpModule.register', () => {
  const linkSigner = { sign: async () => 'https://signed.test/x' };

  it('passes the gate switch and the signer to the executor', () => {
    expect(optionsOf(DocumentsHttpModule.register({ operations: DocumentsService, fileAccessGuard: true, linkSigner }))).toEqual({ fileAccessGuard: true, linkSigner });
  });

  it('defaults to no gate and no signer, as before', () => {
    expect(optionsOf(DocumentsHttpModule.register({ operations: DocumentsService }))).toEqual({ fileAccessGuard: false, linkSigner: null });
    expect(optionsOf(DocumentsHttpModule.register({ operations: DocumentsService, fileAccessGuard: true, linkSigner: null }))).toEqual({ fileAccessGuard: true, linkSigner: null });
  });
});
