import { BadRequestException } from '@nestjs/common';
import { EXP, ExpKey, keysForIncludes } from '@app/global/utility/module-permission/exports-keys';

/**
 * Exports and outputs card (front-end plan 2026-12-13-exports-and-outputs-card, owner D4 / D5 (a)): the keys a package
 * needs. A new package: Prepare a case package, or Export a linked bundle for a linked bundle (isHyperlink, or the
 * hyperlink route), and each include's data key. A re-run (retry / start of a stored package): Regenerate outputs and
 * what a new one would need, from the stored row. Keys come back once each, in the card's order (the refusal names the
 * first that is off).
 */
const KEY_ORDER: readonly ExpKey[] = Object.values(EXP);
const inOrder = (keys: Iterable<ExpKey>): ExpKey[] => {
    const wanted = new Set(keys);
    return KEY_ORDER.filter((k) => wanted.has(k));
};

/** The includes list of a jInclude value (an object, or JSON text of one), as the package builder reads it. */
function includesOf(value: unknown): unknown {
    return value !== null && typeof value === 'object' && !Array.isArray(value) ? (value as { includes?: unknown }).includes : undefined;
}

export interface PackageRequest {
    isHyperlink?: unknown;
    /** JSON text `{ includes, sections }` (the downloadReq DTO), as et_insert_download_process stores it. */
    jInclude?: unknown;
}

/** The keys a new package needs; 400 when jInclude is text that is not JSON (the function could not read it either). */
export function packageCreateKeys(body: PackageRequest, hyperlinkRoute = false): ExpKey[] {
    let parsed: unknown;
    if (typeof body.jInclude === 'string' && body.jInclude !== '') {
        try {
            parsed = JSON.parse(body.jInclude);
        } catch {
            throw new BadRequestException({ msg: -1, value: 'The package options could not be read' });
        }
    }
    const base = hyperlinkRoute || body.isHyperlink === true ? EXP.LINKED_BUNDLE : EXP.PREPARE;
    return inOrder([base, ...keysForIncludes(includesOf(parsed))]);
}

export interface StoredPackage {
    isHyperlink?: unknown;
    /** ProcessMaster.jInclude (jsonb; absent on a database from before it existed). */
    jInclude?: unknown;
}

/** The keys a re-run of a stored package needs: Regenerate outputs and the keys a new one would need. */
export function packageRerunKeys(stored: StoredPackage): ExpKey[] {
    let value = stored.jInclude;
    if (typeof value === 'string') {
        try {
            value = JSON.parse(value);
        } catch {
            value = undefined; // the builder cannot read it either: no include is built
        }
    }
    const base = stored.isHyperlink === true ? EXP.LINKED_BUNDLE : EXP.PREPARE;
    return inOrder([base, EXP.REGENERATE, ...keysForIncludes(includesOf(value))]);
}
