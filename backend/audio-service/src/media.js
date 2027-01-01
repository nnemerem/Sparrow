import { spawn } from 'node:child_process';

const MAX_STDERR = 32 * 1024;

export class MediaProcessError extends Error {
  constructor(message, code = 'media_processing_failed') {
    super(message);
    this.name = 'MediaProcessError';
    this.code = code;
  }
}

function run(command, args, timeoutMs, onStdout = null) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      shell: false,
      windowsHide: true,
      stdio: ['ignore', onStdout ? 'pipe' : 'ignore', 'pipe'],
    });
    let stderr = '';
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      child.kill('SIGKILL');
      reject(new MediaProcessError('Media processing timed out.', 'media_timeout'));
    }, timeoutMs);
    child.stderr.on('data', (chunk) => {
      if (stderr.length < MAX_STDERR) stderr += chunk.toString('utf8').slice(0, MAX_STDERR - stderr.length);
    });
    if (onStdout) child.stdout.on('data', onStdout);
    child.on('error', (error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(new MediaProcessError(`Media tool could not start: ${error.message}`));
    });
    child.on('close', (code, signal) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (code === 0) {
        resolve({ stderr });
      } else {
        const detail = stderr.trim().split('\n').at(-1)?.slice(0, 500) ?? `exit ${code ?? signal}`;
        reject(new MediaProcessError(`Media processing failed: ${detail}`));
      }
    });
  });
}

export function createMediaTools(config) {
  const runTool = (command, args, onStdout = null) => run(command, args, config.processTimeoutMs, onStdout);

  return Object.freeze({
    async verify() {
      let filters = '';
      let version = '';
      await Promise.all([
        runTool(config.ffmpegPath, ['-hide_banner', '-filters'], (chunk) => { filters += chunk.toString('utf8'); }),
        runTool(config.ffprobePath, ['-version'], (chunk) => { version += chunk.toString('utf8'); }),
      ]);
      if (!/\brubberband\b/.test(filters)) {
        throw new MediaProcessError(
          'FFmpeg was built without librubberband; high-quality rendering is unavailable.',
          'rubberband_unavailable',
        );
      }
      return { rubberband: true, ffprobe: version.split('\n')[0] };
    },

    async probe(file, maxDurationSeconds = config.maxDurationSeconds) {
      let output = '';
      await runTool(config.ffprobePath, [
        '-v', 'error',
        '-show_entries', 'format=duration,format_name:stream=index,codec_type,codec_name,sample_rate,channels',
        '-of', 'json', file,
      ], (chunk) => { output += chunk.toString('utf8'); });
      let parsed;
      try {
        parsed = JSON.parse(output);
      } catch {
        throw new MediaProcessError('FFprobe returned invalid metadata.', 'invalid_audio');
      }
      const stream = parsed.streams?.find((candidate) => candidate.codec_type === 'audio');
      const seconds = Number(parsed.format?.duration);
      const sampleRate = Number(stream?.sample_rate);
      const channels = Number(stream?.channels);
      if (!stream || !Number.isFinite(seconds) || seconds <= 0 || seconds > maxDurationSeconds ||
          !Number.isInteger(sampleRate) || sampleRate < 8000 || sampleRate > 192000 ||
          !Number.isInteger(channels) || channels < 1 || channels > 8) {
        throw new MediaProcessError('The file has no supported audio stream or exceeds the duration limit.', 'invalid_audio');
      }
      return {
        durationMs: Math.max(1, Math.round(seconds * 1000)),
        sampleRate,
        channels,
        codecName: stream.codec_name,
        formatName: parsed.format?.format_name ?? '',
      };
    },

    async extract(input, output) {
      await runTool(config.ffmpegPath, [
        '-nostdin', '-v', 'error', '-y', '-i', input,
        '-map', '0:a:0', '-vn', '-ac', '2', '-ar', '48000',
        '-c:a', 'pcm_s24le', output,
      ]);
    },

    async probeVideo(file, maxDurationSeconds = config.maxReelSourceDurationSeconds) {
      let output = '';
      await runTool(config.ffprobePath, [
        '-v', 'error',
        '-show_entries', 'format=duration,format_name:stream=codec_type,codec_name,width,height,pix_fmt',
        '-of', 'json', file,
      ], (chunk) => { output += chunk.toString('utf8'); });
      let parsed;
      try {
        parsed = JSON.parse(output);
      } catch {
        throw new MediaProcessError('FFprobe returned invalid video metadata.', 'invalid_video');
      }
      const video = parsed.streams?.find((candidate) => candidate.codec_type === 'video');
      const audio = parsed.streams?.find((candidate) => candidate.codec_type === 'audio');
      const seconds = Number(parsed.format?.duration);
      const formatName = parsed.format?.format_name ?? '';
      if (!video || !Number.isFinite(seconds) || seconds <= 0 || seconds > maxDurationSeconds ||
          !Number.isInteger(video.width) || video.width < 2 || video.width > 7680 ||
          !Number.isInteger(video.height) || video.height < 2 || video.height > 4320 ||
          !/mov|mp4|m4a|3gp|3g2|mj2/.test(formatName)) {
        throw new MediaProcessError('The file is not a supported MP4/QuickTime video or exceeds the duration limit.', 'invalid_video');
      }
      return {
        durationMs: Math.max(1, Math.round(seconds * 1000)),
        width: video.width,
        height: video.height,
        codecName: video.codec_name,
        pixelFormat: video.pix_fmt,
        audioCodecName: audio?.codec_name,
        formatName,
      };
    },

    async trimVideo(input, output, startMs, endMs) {
      await runTool(config.ffmpegPath, [
        '-nostdin', '-v', 'error', '-y', '-i', input,
        '-ss', (startMs / 1000).toFixed(3), '-t', ((endMs - startMs) / 1000).toFixed(3),
        '-map', '0:v:0', '-map', '0:a:0?',
        '-vf', buildVideoFilter(), '-af', 'asetpts=PTS-STARTPTS,aresample=48000',
        '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '23', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-b:a', '128k', '-movflags', '+faststart',
        '-map_metadata', '-1', '-map_chapters', '-1', output,
      ]);
    },

    async render(input, output, settings, sourceChannels) {
      await runTool(config.ffmpegPath, [
        '-nostdin', '-v', 'error', '-y', '-i', input,
        '-map', '0:a:0', '-vn', '-af', buildAudioFilter(settings, sourceChannels),
        '-ar', '48000', '-c:a', 'pcm_s24le', output,
      ]);
    },

    async waveform(input, durationMs, bucketTarget = 2000) {
      return analyzeWaveform(config, input, durationMs, bucketTarget);
    },
  });
}

export function buildVideoFilter() {
  return "setpts=PTS-STARTPTS,scale='min(1080,iw)':'min(1920,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p";
}

export function buildAudioFilter(settings, sourceChannels) {
  const pitch = Math.pow(2, settings.pitchSemitones / 12).toFixed(8);
  const filters = [
    `atrim=start=${(settings.startMs / 1000).toFixed(3)}:end=${(settings.endMs / 1000).toFixed(3)}`,
    'asetpts=PTS-STARTPTS',
    `rubberband=tempo=${settings.speed}:pitch=${pitch}:pitchq=quality:transients=smooth:detector=soft:phase=laminar:window=long:smoothing=on:formant=preserved:channels=together`,
  ];

  if (sourceChannels === 1) {
    if (settings.channelMode === 'stereo') filters.push('pan=stereo|c0=c0|c1=c0');
    else if (settings.channelMode === 'left_minus_right') filters.push('volume=0');
    else filters.push('aformat=channel_layouts=mono');
  } else {
    const channelFilters = {
      stereo: 'aformat=channel_layouts=stereo',
      mono_left: 'pan=mono|c0=c0',
      mono_right: 'pan=mono|c0=c1',
      left_minus_right: 'pan=mono|c0=c0-c1',
      mono: 'pan=mono|c0=0.5*c0+0.5*c1',
    };
    filters.push(channelFilters[settings.channelMode]);
  }
  filters.push('aresample=48000', 'alimiter=limit=0.999:attack=5:release=50:level=false');
  return filters.join(',');
}

async function analyzeWaveform(config, input, durationMs, bucketTarget) {
  const sampleRate = 8000;
  const estimatedFrames = Math.max(1, Math.round(durationMs * sampleRate / 1000));
  const bucketCount = Math.max(1, Math.min(bucketTarget, Math.ceil(durationMs / 50), estimatedFrames));
  const buckets = Array.from({ length: bucketCount }, () => (
    [0, 1].map(() => ({ min: Infinity, max: -Infinity, sumSquares: 0, count: 0 }))
  ));
  let stderr = '';
  let pending = Buffer.alloc(0);
  let frameIndex = 0;

  const consume = (chunk) => {
    const data = pending.length ? Buffer.concat([pending, chunk]) : chunk;
    const completeLength = data.length - (data.length % 8);
    for (let offset = 0; offset < completeLength; offset += 8) {
      const bucketIndex = Math.min(bucketCount - 1, Math.floor(frameIndex * bucketCount / estimatedFrames));
      for (let channel = 0; channel < 2; channel++) {
        const sample = data.readFloatLE(offset + channel * 4);
        if (!Number.isFinite(sample)) continue;
        const bucket = buckets[bucketIndex][channel];
        bucket.min = Math.min(bucket.min, sample);
        bucket.max = Math.max(bucket.max, sample);
        bucket.sumSquares += sample * sample;
        bucket.count++;
      }
      frameIndex++;
    }
    pending = data.subarray(completeLength);
  };

  await new Promise((resolve, reject) => {
    const child = spawn(config.ffmpegPath, [
      '-nostdin', '-v', 'error', '-i', input, '-map', '0:a:0',
      '-aformat=channel_layouts=stereo', '-ar', String(sampleRate),
      '-f', 'f32le', '-ac', '2', 'pipe:1',
    ], { shell: false, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
    let settled = false;
    const finish = (error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (error) reject(error); else resolve();
    };
    const timer = setTimeout(() => {
      child.kill('SIGKILL');
      finish(new MediaProcessError('Waveform analysis timed out.', 'media_timeout'));
    }, config.processTimeoutMs);
    child.stdout.on('data', consume);
    child.stderr.on('data', (chunk) => {
      if (stderr.length < MAX_STDERR) stderr += chunk.toString('utf8').slice(0, MAX_STDERR - stderr.length);
    });
    child.on('error', (error) => finish(new MediaProcessError(error.message)));
    child.on('close', (code) => {
      if (code === 0) finish();
      else finish(new MediaProcessError(`Waveform analysis failed: ${stderr.slice(-500)}`));
    });
  });
  if (frameIndex === 0) throw new MediaProcessError('No PCM samples were decoded.', 'invalid_audio');

  const rounded = (value) => Math.round(value * 100000) / 100000;
  return {
    version: 1,
    sampleRate,
    bucketCount,
    durationMs,
    channels: [0, 1].map((channel) => ({
      min: buckets.map((pair) => pair[channel].count ? rounded(pair[channel].min) : 0),
      max: buckets.map((pair) => pair[channel].count ? rounded(pair[channel].max) : 0),
      rms: buckets.map((pair) => pair[channel].count ? rounded(Math.sqrt(pair[channel].sumSquares / pair[channel].count)) : 0),
    })),
  };
}
