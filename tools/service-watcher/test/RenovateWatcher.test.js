const { test, afterEach, mock } = require("node:test");
const assert = require("node:assert/strict");
const RenovateWatcher = require("../src/services/renovate/RenovateWatcher");

const DASHBOARD_URL = "https://github.com/patmoreau/my-homelab/issues/1";
const IMMICH =
  " - [ ] <!-- approve-branch=renovate/major-immich-monorepo -->chore(deps): update immich monorepo to v4 (`ghcr.io/immich-app/immich-machine-learning`, `ghcr.io/immich-app/immich-server`)";
const POSTGRES =
  " - [ ] <!-- approve-branch=renovate/postgres-19.x -->chore(deps): update postgres docker tag to v19";

const reply = (json, ok = true) => ({ ok, status: ok ? 200 : 403, json: async () => json });

// Answers the watcher's three GitHub requests; `body` is the Dependency Dashboard text.
const stubGitHub = (body) =>
  mock.method(globalThis, "fetch", async (url) =>
    reply(url.includes("/search/") ? { total_count: 3 } : { body }),
  );

const statusFor = async (...lines) => {
  stubGitHub(lines.join("\n"));
  const watcher = new RenovateWatcher();
  await watcher.poll();
  return watcher.getStatus();
};

afterEach(() => mock.restoreAll());

test("ShouldListPendingApprovalsInDashboardOrder", async () => {
  const { items, approvals } = await statusFor("## Pending Approval", IMMICH, POSTGRES);

  assert.deepEqual(
    items.map(({ title, url }) => ({ title, url })),
    [
      { title: "immich monorepo to v4", url: DASHBOARD_URL },
      { title: "postgres docker tag to v19", url: DASHBOARD_URL },
    ],
  );
  assert.equal(approvals, 2);
});

test("ShouldTellApprovalsFromRateLimitedUpdates", async () => {
  const { items } = await statusFor(
    POSTGRES,
    " - [ ] <!-- unschedule-branch=renovate/traefik-3.x -->fix(deps): update traefik docker tag to v3.9.0",
  );

  assert.deepEqual(items, [
    { title: "postgres docker tag to v19", kind: "approval", url: DASHBOARD_URL },
    { title: "traefik docker tag to v3.9.0", kind: "scheduled", url: DASHBOARD_URL },
  ]);
});

test("ShouldReportNothingPendingWhenDashboardBodyIsNull", async () => {
  stubGitHub(null);
  const watcher = new RenovateWatcher();
  await watcher.poll();

  const { open, approvals, items } = watcher.getStatus();
  assert.deepEqual({ open, approvals, items }, { open: 3, approvals: 0, items: [] });
});

test("ShouldReportNothingPendingWhenDashboardHasNoPendingSection", async () => {
  const { approvals, items } = await statusFor("## Detected Dependencies", "None detected");

  assert.deepEqual({ approvals, items }, { approvals: 0, items: [] });
});

test("ShouldIgnoreCheckboxesThatAreNotPendingUpdates", async () => {
  const { items } = await statusFor(
    " - [ ] <!-- approve-all-pending-prs -->🔐 **Create all pending approval PRs at once** 🔐",
    " - [ ] <!-- rebase-branch=renovate/grafana-monorepo -->[chore(deps): update grafana/grafana docker tag to v13.4.1](../pull/98)",
    " - [ ] <!-- rebase-all-open-prs -->**Click on this checkbox to rebase all open PRs at once**",
    "- [ ] <!-- manual job -->Check this box to trigger a request for Renovate to run again on this repository",
  );

  assert.deepEqual(items, []);
});

test("ShouldIgnoreTickedUpdates", async () => {
  const { items } = await statusFor(IMMICH.replace("[ ]", "[x]"), POSTGRES);

  assert.deepEqual(
    items.map(({ title }) => title),
    ["postgres docker tag to v19"],
  );
});

test("ShouldKeepLastListWhenGitHubFails", async () => {
  mock.method(console, "error", () => {});
  stubGitHub(POSTGRES);
  const watcher = new RenovateWatcher();
  await watcher.poll();
  const before = watcher.getStatus();

  mock.method(globalThis, "fetch", async () => reply({}, false));
  await watcher.poll();

  assert.equal(before.items.length, 1);
  assert.deepEqual(watcher.getStatus(), before);
});

test("ShouldReportNullCountsAndNoItemsBeforeFirstGoodPoll", async () => {
  mock.method(console, "error", () => {});
  mock.method(globalThis, "fetch", async () => reply({}, false));
  const watcher = new RenovateWatcher();
  await watcher.poll();

  assert.deepEqual(watcher.getStatus(), {
    open: null,
    renovate: null,
    approvals: null,
    items: [],
    lastCheck: null,
  });
});
