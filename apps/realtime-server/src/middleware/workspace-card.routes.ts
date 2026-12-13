import { matchReaderRoute } from '@app/global/utility/module-permission/reader-card-plans';
import { WORK_UIMODE_ROUTE, WorkRoute, workFactTasksRoute } from '@app/global/utility/module-permission/workspace-card-check';

/**
 * Workspace card (front-end plan 2026-12-13-workspace-card, owner D1 + D4 (a)): the realtime-server routes of the card.
 * Switching to Advanced mode needs Use Advanced mode (back to Essential never); the task reads of a fact need View tasks
 * (TS, switch rule) in the fact's stored case. The plans are shared with coreapi (@app/global workspace-card-check).
 */
export const WORKSPACE_RT_ROUTES: readonly WorkRoute[] = Object.freeze([
    WORK_UIMODE_ROUTE,
    workFactTasksRoute('fact/facttask'),
    workFactTasksRoute('factsheet/tasks'),
]);

/** The card route of a realtime-server request, or undefined. */
export const workspaceRtRouteOf = (method: string, url: string): WorkRoute | undefined =>
    matchReaderRoute(WORKSPACE_RT_ROUTES, method, url);
