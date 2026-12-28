import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createMediaTools } from './media.js';

function run(command, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { shell: false, stdio: ['ignore', 'ignore', 'pipe'] });
    let stderr = '';
    child.stderr.on('data', (chunk) => { stderr += chunk.toString('utf8').slice(0, 4096); });
    child.on('error', reject);
    child.on('close', (code) => {
      if (code === 0) resolve();
      else reject(new Error(`Media smoke command failed (${code}): ${stderr.slice(-1000)}`));
    });
  });
}

const directory = await mkdtemp(join(tmpdir(), 'sparrow-reel-trim-smoke-'));
try {
  const ffmpegPath = process.env.FFMPEG_PATH ?? 'ffmpeg';
  const ffprobePath = process.env.FFPROBE_PATH ?? 'ffprobe';
  const tools = createMediaTools({
    ffmpegPath,
    ffprobePath,
    processTimeoutMs: 120000,
    maxReelSourceDurationSeconds: 10,
  });
  const source = join(directory, 'source.mp4');
  const output = join(directory, 'output.mp4');
  await run(ffmpegPath, [
    '-nostdin', '-v', 'error', '-y',
    '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30:duration=2',
    '-f', 'lavfi', '-i', 'sine=frequency=1000:sample_rate=48000:duration=2',
    '-map', '0:v:0', '-map', '1:a:0',
    '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest', source,
  ]);
  await tools.trimVideo(source, output, 250, 1250);
  const probe = await tools.probeVideo(output);
  if (probe.codecName !== 'h264' || probe.pixelFormat !== 'yuv420p' ||
      probe.audioCodecName !== 'aac' || probe.width > 1080 || probe.height > 1920 ||
      probe.width % 2 !== 0 || probe.height % 2 !== 0 ||
      Math.abs(probe.durationMs - 1000) > 500) {
    throw new Error(`Unexpected trimmed probe: ${JSON.stringify(probe)}`);
  }

  const silentSource = join(directory, 'silent-source.mp4');
  const silentOutput = join(directory, 'silent-output.mp4');
  await run(ffmpegPath, [
    '-nostdin', '-v', 'error', '-y',
    '-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=30:duration=1',
    '-an', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', silentSource,
  ]);
  await tools.trimVideo(silentSource, silentOutput, 100, 600);
  const silentProbe = await tools.probeVideo(silentOutput);
  if (silentProbe.audioCodecName !== undefined ||
      Math.abs(silentProbe.durationMs - 500) > 500) {
    throw new Error(`Unexpected silent trim probe: ${JSON.stringify(silentProbe)}`);
  }
  console.log('Reel trim smoke passed for video with audio and silent video.');
} finally {
  await rm(directory, { recursive: true, force: true });
}
