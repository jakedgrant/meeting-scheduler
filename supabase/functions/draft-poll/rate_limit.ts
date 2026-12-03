// Per-user limit kept in this isolate's memory. Best effort only: Supabase runs
// several isolates and recycles them, so a durable limit needs a table (see report).

export class RateLimiter {
  private readonly hits = new Map<string, number[]>();

  constructor(
    private readonly limit = 20,
    private readonly windowMs = 10 * 60_000,
    private readonly maxUsers = 10_000,
  ) {}

  /** Records a hit and returns 0, or returns the seconds to wait when over the limit. */
  take(userId: string, nowMs: number): number {
    const recent = (this.hits.get(userId) ?? []).filter((t) =>
      t > nowMs - this.windowMs
    );
    if (recent.length >= this.limit) {
      this.hits.set(userId, recent);
      return Math.max(1, Math.ceil((recent[0] + this.windowMs - nowMs) / 1000));
    }
    recent.push(nowMs);
    this.hits.delete(userId); // re-insert so the map stays in least-recently-used order
    this.hits.set(userId, recent);
    if (this.hits.size > this.maxUsers) {
      const oldest = this.hits.keys().next().value;
      if (oldest !== undefined) this.hits.delete(oldest);
    }
    return 0;
  }
}
