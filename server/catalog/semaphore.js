// Bounded concurrency for external process fan-out.
//
// yt-dlp spawns a Python interpreter that lives for up to YTDLP_TIMEOUT_MS, so
// an unbounded fallback let a single client turn its request rate limit into the
// same number of concurrent processes. Requests beyond the queue depth fail fast
// with a retryable error instead of piling up.
class BoundedSemaphore {
  constructor({
    maxConcurrent = 1,
    maxQueued = 0,
    label = "task",
    rejectionCode = "semaphore_saturated",
    rejectionStatus = 503,
    rejectionMessage = null,
  } = {}) {
    this.maxConcurrent = Math.max(1, Number(maxConcurrent) || 1);
    this.maxQueued = Math.max(0, Number(maxQueued) || 0);
    this.label = String(label);
    this.rejectionCode = String(rejectionCode);
    this.rejectionStatus = Number(rejectionStatus) || 503;
    this.rejectionMessage = rejectionMessage;
    this.active = 0;
    this.queue = [];
  }

  get pending() {
    return this.queue.length;
  }

  saturatedError() {
    const error = new Error(
      this.rejectionMessage || `Слишком много одновременных операций: ${this.label}`,
    );
    error.code = this.rejectionCode;
    error.status = this.rejectionStatus;
    error.retryable = true;
    return error;
  }

  _release() {
    this.active -= 1;
    const next = this.queue.shift();
    if (next) {
      this.active += 1;
      next();
    }
  }

  async run(operation) {
    if (this.active >= this.maxConcurrent) {
      if (this.queue.length >= this.maxQueued) throw this.saturatedError();
      await new Promise((resolve) => this.queue.push(resolve));
    } else {
      this.active += 1;
    }
    try {
      return await operation();
    } finally {
      this._release();
    }
  }
}

module.exports = { BoundedSemaphore };
