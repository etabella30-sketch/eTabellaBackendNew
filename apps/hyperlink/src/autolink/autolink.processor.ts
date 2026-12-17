import { Process, Processor } from '@nestjs/bull';
import { Job } from 'bull';
import { AutolinkJob } from './autolink-runner';
import { AUTOLINK_QUEUE, AutolinkService } from './autolink.service';

/** One Auto hyperlink run at a time per app; each run uses several link finders (AUTOLINK_WORKERS, default 2). */
@Processor(AUTOLINK_QUEUE)
export class AutolinkProcessor {
  constructor(private readonly autolink: AutolinkService) {}

  @Process({ name: 'AUTOLINK', concurrency: 1 })
  async handle(job: Job<AutolinkJob>) {
    return this.autolink.runJob(job.data);
  }
}
