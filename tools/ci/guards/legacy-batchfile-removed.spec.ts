import * as fs from 'fs';
import * as path from 'path';

/*
 * The 2.0 batch-file service is removed (security review 2026-12-14): the batch/* routes let any case member
 * overwrite documents of any case, and their input reached the ocrbatch Python worker's SQL and file paths.
 * These checks keep it from coming back. The 3.0 batch file is coreapi bundles-creations/updatedetails.
 * The et_batchfile_* procedures and Batchlog tables stay.
 */

const REPO = path.resolve(__dirname, '..', '..', '..');
const read = (file: string): string => fs.readFileSync(path.join(REPO, file), 'utf8');
const exists = (file: string): boolean => fs.existsSync(path.join(REPO, file));

function sourceFiles(dir: string, out: string[] = []): string[] {
  for (const entry of fs.readdirSync(path.join(REPO, dir), { withFileTypes: true })) {
    const file = `${dir}/${entry.name}`;
    if (entry.isDirectory()) {
      if (!['node_modules', '__pycache__', 'assets', 'logs', 'out'].includes(entry.name)) sourceFiles(file, out);
    } else if (/\.(ts|py)$/.test(entry.name) && !/\.spec\.ts$/.test(entry.name)) {
      out.push(file);
    }
  }
  return out;
}

describe('the legacy batch-file service stays removed', () => {
  it.each([
    'apps/batchfile',
    'assets/pythons/batchfile/excel_generator.py',
    'ocrbatch/schedulers/batch_scheduler.py',
    'ocrbatch/tasks/batchfile.py',
    'ocrbatch/tasks/batchTask.py',
    'ocrbatch/utils/generateBatchfile.py',
  ])('has no %s', (file) => {
    expect(exists(file)).toBe(false);
  });

  it('has no batchfile project in nest-cli.json', () => {
    expect(Object.keys(JSON.parse(read('nest-cli.json')).projects)).not.toContain('batchfile');
  });

  it.each([
    'ecosystem.config.js',
    'docker/docker-compose.yml',
    'docker/nginx/nginx.conf',
    'docker/microservices/healthcheck.cjs',
    'Jenkinsfile',
    'tools/ci/affected.js',
    'tools/ci/lib-consumers.json',
  ])('does not deploy or route the app in %s', (file) => {
    // The Kafka topic 'batchfile-response' stays: socket-app still listens on it.
    expect(read(file).replace(/batchfile-response/g, '')).not.toMatch(/batchfile/i);
  });

  it('has no code that writes or reads a batch_download: Redis key', () => {
    const offenders = ['apps', 'libs', 'ocrbatch']
      .flatMap((dir) => sourceFiles(dir))
      .filter((file) => read(file).includes('batch_download:'));
    expect(offenders).toEqual([]);
  });

  it('starts only the OCR scheduler in ocrbatch', () => {
    const main = read('ocrbatch/main.py');
    expect(main).not.toMatch(/BatchScheduler|batch_scheduler|batch_task/);
    expect(main).toContain('OCRScheduler');
  });
});
