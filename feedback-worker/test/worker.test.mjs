import assert from "node:assert/strict";
import test from "node:test";
import worker, { FeedbackGuard } from "../src/index.js";

function createMockKv() {
  const store = new Map();
  return {
    store,
    async put(key, value, opts = {}) {
      store.set(key, {
        value,
        metadata: opts.metadata ? structuredClone(opts.metadata) : undefined,
        expirationTtl: opts.expirationTtl,
      });
    },
    async get(key, opts) {
      const rec = store.get(key);
      if (!rec) return null;
      if (opts && opts.type === "arrayBuffer") {
        return rec.value instanceof ArrayBuffer ? rec.value : rec.value.buffer;
      }
      return rec.value;
    },
    async delete(key) {
      store.delete(key);
    },
    async list({ prefix = "", limit = 1000, cursor } = {}) {
      const keys = Array.from(store.keys())
        .filter((k) => k.startsWith(prefix))
        .sort();
      const start = cursor ? Number(cursor) : 0;
      const slice = keys.slice(start, start + limit);
      const nextIdx = start + slice.length;
      const listComplete = nextIdx >= keys.length;
      return {
        keys: slice.map((name) => ({
          name,
          metadata: store.get(name).metadata,
        })),
        list_complete: listComplete,
        cursor: listComplete ? undefined : String(nextIdx),
      };
    },
  };
}

function createMockNamespace() {
  const instances = new Map();
  return {
    instances,
    idFromName(name) {
      return name;
    },
    get(id) {
      if (!instances.has(id)) {
        const map = new Map();
        const storage = {
          async get(key) { return map.get(key); },
          async put(key, value) { map.set(key, structuredClone(value)); },
          async delete(key) { map.delete(key); },
          async deleteAll() { map.clear(); },
          async setAlarm() {},
        };
        instances.set(id, new FeedbackGuard({ storage }));
      }
      return instances.get(id);
    },
  };
}

const TEST_ADMIN_TOKEN = "test-admin-token-0123456789abcdef0123456789abcdef";

function makeEnv(overrides = {}) {
  return {
    ADMIN_TOKEN: TEST_ADMIN_TOKEN,
    RATE_LIMIT_PER_HOUR: "10",
    RATE_LIMIT_PER_INSTALL_HOUR: "10",
    MAX_BODY_BYTES: "2200000",
    FEEDBACK_KV: createMockKv(),
    FEEDBACK_GUARD: createMockNamespace(),
    ...overrides,
  };
}

function makeReport(overrides = {}) {
  return {
    reference_id: "IKY-ABCD2345",
    type: "bug",
    type_label: "Bug",
    message: "Test feedback report message",
    install_id: "inst-test-0001",
    diagnostics: {
      app: { version: "2.2.0", build: "218", version_code: 2218 },
      device: {
        brand: "Pixel",
        model: "8a",
        android_version: "15",
        abi: "arm64-v8a",
      },
    },
    ...overrides,
  };
}

function postReq(body, { path = "/v1/reports", ip = "203.0.113.10", rawBody } = {}) {
  return new Request(`https://iky-feedback.example.invalid${path}`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "cf-connecting-ip": ip,
    },
    body: rawBody ?? JSON.stringify(body),
  });
}

function adminReq(path, { method = "GET", token = TEST_ADMIN_TOKEN, body } = {}) {
  return new Request(`https://iky-feedback.example.invalid${path}`, {
    method,
    headers: {
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
}

test("POST /v1/reports stores report in KV (180d TTL), returns 201 {id}, and admin CRUD works", async () => {
  const env = makeEnv();
  const fakeJpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]);
  const res = await worker.fetch(
    postReq(
      makeReport({
        reference_id: "IKY-CRUD0001",
        screenshot_jpeg_base64: fakeJpeg.toString("base64"),
      })
    ),
    env
  );
  assert.equal(res.status, 201);
  const body = await res.json();
  assert.equal(body.id, "IKY-CRUD0001");
  assert.equal(body.status, "new");
  assert.equal(body.duplicate, false);

  // TTL check = 180 days
  assert.equal(env.FEEDBACK_KV.store.get("rep:IKY-CRUD0001").expirationTtl, 180 * 86400);

  // Admin auth enforced
  assert.equal((await worker.fetch(adminReq("/v1/reports", { token: "" }), env)).status, 401);
  assert.equal((await worker.fetch(adminReq("/v1/reports", { token: "wrong" }), env)).status, 401);

  // GET list
  const listRes = await worker.fetch(adminReq("/v1/reports?status=new&type=bug&version=2.2.0"), env);
  assert.equal(listRes.status, 200);
  const listJson = await listRes.json();
  assert.equal(listJson.reports.length, 1);
  assert.equal(listJson.reports[0].id, "IKY-CRUD0001");
  assert.equal(listJson.reports[0].has_screenshot, true);

  // GET single
  const singleRes = await worker.fetch(adminReq("/v1/reports/IKY-CRUD0001"), env);
  assert.equal(singleRes.status, 200);
  const singleJson = await singleRes.json();
  assert.equal(singleJson.report.message, "Test feedback report message");
  assert.equal(singleJson.report.screenshot_jpeg_base64, undefined);

  // GET screenshot bytes
  const shotRes = await worker.fetch(adminReq("/v1/reports/IKY-CRUD0001/screenshot"), env);
  assert.equal(shotRes.status, 200);
  assert.equal(shotRes.headers.get("Content-Type"), "image/jpeg");
  const shotBytes = Buffer.from(await shotRes.arrayBuffer());
  assert.deepEqual(shotBytes, fakeJpeg);

  // PATCH status + note
  const patchRes = await worker.fetch(
    adminReq("/v1/reports/IKY-CRUD0001", {
      method: "PATCH",
      body: { status: "fixed", note: "Resolved in 2.2.0" },
    }),
    env
  );
  assert.equal(patchRes.status, 200);
  assert.equal((await patchRes.json()).report.status, "fixed");

  // Status filter reflects update
  const fixedList = await worker.fetch(adminReq("/v1/reports?status=fixed"), env);
  assert.equal((await fixedList.json()).reports.length, 1);

  // Invalid status rejected
  assert.equal(
    (
      await worker.fetch(
        adminReq("/v1/reports/IKY-CRUD0001", { method: "PATCH", body: { status: "bogus" } }),
        env
      )
    ).status,
    400
  );

  // DELETE cleans up report, index, and screenshot
  const delRes = await worker.fetch(
    adminReq("/v1/reports/IKY-CRUD0001", { method: "DELETE" }),
    env
  );
  assert.equal(delRes.status, 200);
  assert.equal((await worker.fetch(adminReq("/v1/reports/IKY-CRUD0001"), env)).status, 404);
  assert.equal((await worker.fetch(adminReq("/v1/reports/IKY-CRUD0001/screenshot"), env)).status, 404);
  assert.equal((await worker.fetch(adminReq("/v1/reports"), env)).status, 200);
  assert.equal((await (await worker.fetch(adminReq("/v1/reports"), env)).json()).reports.length, 0);
});

test("enforces newest-first ordering and pagination cursor", async () => {
  const env = makeEnv();
  const r1 = await worker.fetch(postReq(makeReport({ reference_id: "IKY-PAGE0001" })), env);
  assert.equal(r1.status, 201);
  await new Promise((r) => setTimeout(r, 5));
  const r2 = await worker.fetch(postReq(makeReport({ reference_id: "IKY-PAGE0002" })), env);
  assert.equal(r2.status, 201);

  const page1 = await (await worker.fetch(adminReq("/v1/reports?limit=1"), env)).json();
  assert.equal(page1.reports.length, 1);
  assert.equal(page1.reports[0].id, "IKY-PAGE0002");
  assert.ok(page1.next_cursor);

  const page2 = await (
    await worker.fetch(adminReq(`/v1/reports?limit=1&cursor=${page1.next_cursor}`), env)
  ).json();
  assert.equal(page2.reports.length, 1);
  assert.equal(page2.reports[0].id, "IKY-PAGE0001");
  assert.equal(page2.next_cursor, null);
});

test("idempotency returns 200 duplicate without rewriting, 409 on conflict", async () => {
  const env = makeEnv();
  const r = makeReport({ reference_id: "IKY-DUP00001" });
  assert.equal((await worker.fetch(postReq(r), env)).status, 201);

  const dup = await worker.fetch(postReq(r), env);
  assert.equal(dup.status, 200);
  assert.equal((await dup.json()).duplicate, true);

  const conflict = await worker.fetch(
    postReq(makeReport({ reference_id: "IKY-DUP00001", message: "Changed body text" })),
    env
  );
  assert.equal(conflict.status, 409);
  assert.equal((await conflict.json()).conflict, true);
});

test("enforces both per-IP and per-install rate limits", async () => {
  const env = makeEnv({ RATE_LIMIT_PER_HOUR: "2", RATE_LIMIT_PER_INSTALL_HOUR: "1" });

  // Same install ID from different IPs hits install limit on 2nd report
  assert.equal(
    (await worker.fetch(postReq(makeReport({ reference_id: "IKY-INST0001", install_id: "dev-A" }), { ip: "198.51.100.1" }), env)).status,
    201
  );
  assert.equal(
    (await worker.fetch(postReq(makeReport({ reference_id: "IKY-INST0002", install_id: "dev-A" }), { ip: "198.51.100.2" }), env)).status,
    429
  );

  // Different installs from same IP hit IP limit (2)
  assert.equal(
    (await worker.fetch(postReq(makeReport({ reference_id: "IKY-IPLM0001", install_id: "dev-B" }), { ip: "203.0.113.5" }), env)).status,
    201
  );
  assert.equal(
    (await worker.fetch(postReq(makeReport({ reference_id: "IKY-IPLM0002", install_id: "dev-C" }), { ip: "203.0.113.5" }), env)).status,
    201
  );
  assert.equal(
    (await worker.fetch(postReq(makeReport({ reference_id: "IKY-IPLM0003", install_id: "dev-D" }), { ip: "203.0.113.5" }), env)).status,
    429
  );
});

test("validates JSON <= 32 KB, rejects HTML, CORS, plaintext HTTP, and missing ADMIN_TOKEN", async () => {
  const env = makeEnv();
  assert.equal((await worker.fetch(postReq(makeReport({ message: "<b>hi</b>" })), env)).status, 400);
  assert.equal((await worker.fetch(postReq(makeReport({ message: "a".repeat(2600) })), env)).status, 400);
  assert.equal(
    (await worker.fetch(postReq(makeReport({ diagnostics: { blob: "x".repeat(33000) } })), env)).status,
    413
  );
  assert.equal(
    (await worker.fetch(new Request("https://iky-feedback.example.invalid/v1/reports", { method: "OPTIONS" }), env)).status,
    403
  );
  assert.equal(
    (await worker.fetch(new Request("https://iky-feedback.example.invalid/v1/reports", {
      method: "POST",
      headers: { "Content-Type": "application/json", "cf-visitor": '{"scheme":"http"}' },
      body: JSON.stringify(makeReport()),
    }), env)).status,
    403
  );
  const noAdmin = makeEnv({ ADMIN_TOKEN: "" });
  assert.equal((await worker.fetch(adminReq("/v1/reports"), noAdmin)).status, 503);
});

test("sends optional Telegram alert only when both Telegram secrets exist", async () => {
  const origFetch = globalThis.fetch;
  let tgCalls = 0;
  globalThis.fetch = async (url) => {
    if (String(url).includes("api.telegram.org")) {
      tgCalls += 1;
      return new Response(JSON.stringify({ ok: true }), { status: 200 });
    }
    return new Response("unexpected", { status: 500 });
  };
  try {
    const noTgEnv = makeEnv();
    assert.equal((await worker.fetch(postReq(makeReport({ reference_id: "IKY-NOTG0001" })), noTgEnv)).status, 201);
    assert.equal(tgCalls, 0);

    const tgEnv = makeEnv({
      TELEGRAM_BOT_TOKEN: "123456789:FakeTestTokenNotReal_000000000000000",
      TELEGRAM_CHAT_ID: "987654321",
    });
    assert.equal((await worker.fetch(postReq(makeReport({ reference_id: "IKY-WITHTG01" })), tgEnv)).status, 201);
    assert.equal(tgCalls, 1);
  } finally {
    globalThis.fetch = origFetch;
  }
});
