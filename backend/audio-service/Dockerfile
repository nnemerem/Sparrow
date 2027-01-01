FROM node:22-bookworm-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends ffmpeg librubberband2 ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund
COPY src ./src

# Fail the image build unless this exact FFmpeg supports the production DSP
# chain. This is intentionally not replaced with atempo/asetrate fallbacks.
RUN ffmpeg -hide_banner -filters | grep -q rubberband \
    && ffmpeg -nostdin -v error -f lavfi \
      -i "sine=frequency=1000:sample_rate=48000:duration=1" \
      -af "atrim=start=0.000:end=1.000,asetpts=PTS-STARTPTS,rubberband=tempo=1.5:pitch=1.12246205:pitchq=quality:transients=smooth:detector=soft:phase=laminar:window=long:smoothing=on:formant=preserved:channels=together,pan=mono|c0=0.5*c0+0.5*c1,aresample=48000,alimiter=limit=0.999:attack=5:release=50:level=false" \
      -ar 48000 -c:a pcm_s24le -y /tmp/sparrow-dsp-smoke.wav \
    && ffprobe -v error -show_entries stream=codec_name,sample_rate,channels -of json /tmp/sparrow-dsp-smoke.wav \
    && rm /tmp/sparrow-dsp-smoke.wav

# Exercise the exact Reel trim/probe implementation with and without audio.
# Image builds fail rather than deploying an unverified video filter chain.
RUN node src/reel_trim_smoke.js

ENV NODE_ENV=production \
    PORT=8080
EXPOSE 8080
USER node
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:8080/health/live').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))"
CMD ["node", "src/server.js"]
