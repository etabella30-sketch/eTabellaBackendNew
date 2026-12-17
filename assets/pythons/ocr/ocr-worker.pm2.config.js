// pm2 config of the OCR worker (plan: FE qa-reports/ocr-cpu-2026-12-16; P2, 2026-12-16).
// Installed on 46.202.166.124 in /opt/etabella-ocr, pm2 app 'ocr-worker', 2026-12-16 (owner's yes). The separate OCR
// server later gets the same folder, its own OCR_WORKER_ID and OCR_SLOTS.
// Never start, restart or edit the old pm2 app 'ocr' (backapi/ocrProcess): it overwrites originals.
//
//   cd <this folder>; pm2 start ocr-worker.pm2.config.js
//
// Needs, next to this file: a Python venv in ./venv with requirements.txt, and .env.ocr (OCR_DB_DSN, DO_SPACES_*,
// DO_S3) readable only by the worker's user. Secrets go in .env.ocr, never in this file.
//
// kill_timeout 60 s: on restart or stop pm2 sends SIGINT, waits this long, then SIGKILL. The worker stops handing out
//   pages, finishes the pages in hand (a PP-OCRv6 page takes up to ~20 s on 46.202), keeps them, and puts the file back
//   in the queue; the next start reads only the pages still missing. pm2's default (1.6 s) killed pages mid-way, so
//   every restart counted as a lost file and the third one failed it.
// treekill: pm2 sends the signal to the reading processes too; they ignore it, and the worker decides (ocr_document).
// OCR_WORKER_ID: one fixed name per worker, never shared by two workers. A restarted worker then takes back its own
//   unfinished file at once (migration 16g) instead of after 5 minutes without a heartbeat.
// OCR_SLOTS 7 of the 8 vCPUs and nice 19: the API apps on the same server always come first.
// OCR_POOL_IDLE_SECONDS: the reading processes (with the models loaded) are let go after 5 idle minutes.
// interpreter: an absolute path from this file's folder. pm2 checks it with path.resolve() against the folder pm2
//   itself runs in; after a reboot pm2 restores its apps from another folder, and './venv/bin/python' failed there.
const path = require('path');

module.exports = {
  apps: [
    {
      name: 'ocr-worker',
      script: 'ocr_worker.py',
      args: '--env-file .env.ocr',
      interpreter: path.join(__dirname, 'venv', 'bin', 'python'),
      cwd: __dirname,
      instances: 1,
      exec_mode: 'fork',
      autorestart: true,
      restart_delay: 10000,
      kill_timeout: 60000,
      treekill: true,
      env: {
        OCR_WORKER_ID: 'ocr-46-202-1',
        OCR_SLOTS: '7',
        OCR_NICE: '19',
        OCR_DPI: '300',
        OCR_POOL_IDLE_SECONDS: '300',
        OCR_WORK_DIR: '/var/lib/etabella-ocr',
        PYTHONUNBUFFERED: '1',
      },
    },
  ],
};
