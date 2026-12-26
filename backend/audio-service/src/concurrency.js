/** Small dependency-free semaphore for uploads and FFmpeg workers. */
export class ConcurrencyLimiter {
  constructor(limit) {
    if (!Number.isInteger(limit) || limit < 1) throw new Error('Limit must be positive.');
    this.limit = limit;
    this.active = 0;
    this.waiting = [];
  }

  async run(task) {
    if (this.active >= this.limit) {
      // The permit is transferred directly by the previous caller's finally
      // block; active therefore stays unchanged while this task is queued.
      await new Promise((resolve) => this.waiting.push(resolve));
    } else {
      this.active++;
    }
    try {
      return await task();
    } finally {
      const next = this.waiting.shift();
      if (next) next();
      else this.active--;
    }
  }
}
