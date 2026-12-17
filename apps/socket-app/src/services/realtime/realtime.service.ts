import { Injectable, Logger, Optional } from '@nestjs/common';
import { Server } from 'socket.io';
import { UsersService } from '../users/users.service';
import { wsVerifiedUserId } from '@app/global/utility/ws-auth/ws-auth';
import { DbService } from '@app/global/db/pg/db.service';
import { SocketRoomAccess, isUuid } from '../../events/socket-room-access';

/** The joined `U<userId>` rooms of the given users, whatever the case their token wrote the id in. */
export function userRoomsFor(server: Pick<Server, 'sockets'> | undefined, recipients: unknown): string[] {
    if (!Array.isArray(recipients) || !recipients.length) return [];
    const wanted = new Set(recipients.filter((id): id is string => typeof id === 'string' && !!id.trim()).map(id => `u${id.trim().toLowerCase()}`));
    if (!wanted.size) return [];
    const joined: Iterable<string> = server?.sockets?.adapter?.rooms?.keys?.() ?? [];
    const rooms: string[] = [];
    for (const room of joined) {
        if (typeof room === 'string' && room.startsWith('U') && wanted.has(room.toLowerCase())) rooms.push(room);
    }
    return rooms;
}

@Injectable()
export class RealtimeService {


    private server: Server;
    public setServer(server: Server) {
        this.server = server;
    }
    private readonly logger = new Logger('socket-app');
    /** Task 24 fix round 1 (C1): the FACT room's rule, for the U rooms a comment may go to; none without a database. */
    private readonly access?: SocketRoomAccess;

    constructor(
        // @Inject('WEB_SOCKET_SERVER') private socket: Server, 
        private user: UsersService,
        @Optional() db?: DbService) {
        if (db) this.access = new SocketRoomAccess(db, (msg) => this.logger.error(`[comments] ${msg}`));
    }


    async emitMsg(value: any, topic?: string) {
        const event = value?.event;
        const status = value?.data?.data?.status;

        // PUBLISH-TRANSCRIPT 'S' (success) fires once the local Electron publisher
        // has finished generating the per-user final transcripts. Every user who
        // currently has the draft open in <individual-doc> needs to see the
        // "Final transcript now available" modal — not just the admin who clicked
        // publish. The previous routing (`to(\`U${nMasterid}\`)`) only delivered
        // the event to the admin's own user-room, so other viewers never received
        // the modal.
        //
        // The frontend listener (individual-doc.component.ts) already gates the
        // popup on having an open session document with a non-null nSesid, so
        // broadcasting to every connected socket is safe — clients without a
        // matching open doc simply drop the event.
        //
        // We keep 'P' (in-progress) and 'F' (failure) payloads routed to the
        // admin's user-room so the publish-progress bar in the transcript-table
        // view doesn't flicker on every other user's screen.
        if (event === 'PUBLISH-TRANSCRIPT' && status === 'S') {
            this.server.emit(topic ? topic : "realtime-transcript-messages", value);
            return;
        }

        this.server.to(`U${value.data.nMasterid}`).emit(topic ? topic : "realtime-transcript-messages", value);
    }


    /**
     * A new comment goes to the fact's room (viewers with its thread open) and to the own room of
     * each viewer coreapi named in `recipients`, so a Fact can show a "new comment" badge to
     * someone who has not opened its thread. One `to([...])` call: a socket in both rooms hears
     * it once. Room names are exact, and a user's room is `U` + the id in their token, so a
     * recipient id is matched to the joined rooms without regard to case.
     * Task 24 fix round 1 (C1): a U room only for a recipient the FACT room's own rule still admits (view AND the
     * Task 20 B2 read rule, the access limit while CASE_ACCESS_ENFORCE is on), re-checked here whatever the sender
     * said; a failed check, or no database, sends to nobody beyond the confirmed ones. The fact's room is unchanged
     * (its sockets are admitted and re-checked by the same rule).
     */
    async emitCommentMsg(value: any, topic?: string) {
        try {
            const readers = this.access ? await this.access.commentReaders(value?.nFSid, value?.recipients) : [];
            const rooms = [`FACT_${value.nFSid}`, ...userRoomsFor(this.server, readers)];
            this.server.to(rooms).emit(topic ? topic : "factsheet-comments", value);
        } catch (error) {
            console.error(error)
        }

    }

    /** Personal metadata invalidations go only to authenticated sockets.
     * Legacy anonymous clients may join arbitrary U rooms in transition mode,
     * so room membership alone is not an authorization check. */
    async emitPrivateGroupsChanged(value: unknown): Promise<void> {
        const userId = (value as { userId?: unknown } | null)?.userId;
        if (typeof userId !== 'string' || !isUuid(userId) || !this.server) return;
        try {
            const rooms = userRoomsFor(this.server, [userId]);
            if (!rooms.length) return;
            const sockets = await this.server.in(rooms).fetchSockets();
            for (const socket of sockets) {
                if (wsVerifiedUserId(socket)?.toLowerCase() === userId.toLowerCase()) {
                    socket.emit('private-groups-changed');
                }
            }
        } catch {
            // Reconnect and periodic authenticated refetch cover delivery failures.
        }
    }
}
