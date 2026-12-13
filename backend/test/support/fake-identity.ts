// In-memory stand-ins for identity's Prisma client and Redis, just enough for the unit tests of
// AuthService. The end-to-end flow (infra/scripts/auth-flow.mjs) covers the real ones.

type Row = Record<string, unknown>;
type Where = Record<string, unknown>;

function matches(row: Row, where: Where): boolean {
  return Object.entries(where).every(([key, want]) => {
    if (key === 'OR') return (want as Where[]).some((w) => matches(row, w));
    const have = row[key];
    if (want !== null && typeof want === 'object' && !(want instanceof Date)) {
      const op = want as { gt?: Date | bigint; gte?: Date | bigint; lt?: Date | bigint | string };
      if (op.gt !== undefined) return have !== null && (have as Date | bigint) > op.gt;
      if (op.gte !== undefined) return have !== null && (have as Date | bigint) >= op.gte;
      if (op.lt !== undefined) return have !== null && (have as Date | bigint | string) < op.lt;
    }
    if (want instanceof Date) return have instanceof Date && have.getTime() === want.getTime();
    return have === want;
  });
}

/** Runs the fake operation now (as Prisma queues it) and reports a throw as a rejection. */
export function settle<T>(work: () => T): Promise<T> {
  try {
    return Promise.resolve(work());
  } catch (error) {
    return Promise.reject(error instanceof Error ? error : new Error(String(error)));
  }
}

export function table(rows: Row[]) {
  const find = (where: Where) => rows.find((r) => matches(r, where)) ?? null;
  return {
    rows,
    findFirst: ({ where }: { where: Where }) => settle(() => find(where)),
    findUnique: ({ where }: { where: Where }) => settle(() => find(where)),
    findUniqueOrThrow: ({ where }: { where: Where }) =>
      settle(() => {
        const row = find(where);
        if (!row) throw new Error('not found');
        return row;
      }),
    findMany: ({ where }: { where: Where }) =>
      settle(() =>
        rows.filter((r) => matches(r, where)).sort((a, b) => (a.createdAt as Date).getTime() - (b.createdAt as Date).getTime()),
      ),
    count: ({ where }: { where: Where }) => settle(() => rows.filter((r) => matches(r, where)).length),
    create: ({ data }: { data: Row }) =>
      settle(() => {
        rows.push({ revokedAt: null, createdAt: new Date(), ...data });
        return data;
      }),
    createMany: ({ data }: { data: Row[] }) =>
      settle(() => {
        data.forEach((d) => rows.push({ usedAt: null, ...d }));
        return { count: data.length };
      }),
    deleteMany: ({ where }: { where: Where }) =>
      settle(() => {
        const keep = rows.filter((r) => !matches(r, where));
        const count = rows.length - keep.length;
        rows.splice(0, rows.length, ...keep);
        return { count };
      }),
    update: ({ where, data }: { where: Where; data: Row }) =>
      settle(() => {
        const row = find(where);
        if (!row) throw new Error('not found');
        return Object.assign(row, data);
      }),
    upsert: ({ where, create, update }: { where: Where; create: Row; update: Row }) =>
      settle(() => {
        const row = find(where);
        if (row) return Object.assign(row, update);
        rows.push({ ...create });
        return create;
      }),
    updateMany: ({ where, data }: { where: Where; data: Row }) =>
      settle(() => {
        const hit = rows.filter((r) => matches(r, where));
        hit.forEach((r) => Object.assign(r, data));
        return { count: hit.length };
      }),
  };
}

export function fakeDb() {
  const tables = {
    user: table([]),
    session: table([]),
    device: table([]),
    recoveryCode: table([]),
    totpFactor: table([]),
    passwordCredential: table([]),
  };
  return {
    ...tables,
    $transaction: (work: unknown) =>
      typeof work === 'function' ? (work as (tx: unknown) => Promise<unknown>)(tables) : Promise.all(work as Promise<unknown>[]),
  };
}

/** Strings, as Redis stores them; `set` honours `XX` (only if present). Expiry is not simulated. */
export function fakeRedis(store: Map<string, string>) {
  return {
    get: (key: string) => settle(() => store.get(key) ?? null),
    incr: (key: string) =>
      settle(() => {
        const next = Number(store.get(key) ?? 0) + 1;
        store.set(key, String(next));
        return next;
      }),
    expire: () => settle(() => 1),
    del: (key: string) => settle(() => (store.delete(key) ? 1 : 0)),
    set: (key: string, value: string, options?: { condition?: 'XX' }) =>
      settle(() => {
        if (options?.condition === 'XX' && !store.has(key)) return null;
        store.set(key, value);
        return 'OK';
      }),
  };
}
