#!/usr/bin/env python3
"""Export Cloudflare R2 month-to-date usage and estimated cost as node_exporter metrics.

Cloudflare's billing API does not offer R2 charges to an API token in any usable form, so
the cost is estimated from the GraphQL analytics (stored bytes and operation counts) and
R2's list prices, the same way the bill is computed:

- storage: GB-months = sum over days of the day's peak stored bytes / 30;
- operations: Class A and Class B request counts, priced per million;
- the monthly free tier is subtracted before any charge.

The month is the calendar month in UTC, which may not match the account's billing cycle
day. GB is taken as 10^9 bytes. The result is an estimate, not the invoice.

Configuration comes from the environment (see the role's env template).
"""
import calendar
import datetime
import json
import os
import sys
import time
import urllib.request
from typing import NamedTuple

OUT = "/var/lib/node_exporter/textfile/cloudflare_r2.prom"
GRAPHQL = "https://api.cloudflare.com/client/v4/graphql"
GB = 1e9
BILLING_DAYS = 30

CLASS_A = {
    "ListBuckets", "PutBucket", "ListObjects", "PutObject", "CopyObject",
    "CompleteMultipartUpload", "CreateMultipartUpload", "LifecycleStorageTierTransition",
    "ListMultipartUploads", "UploadPart", "UploadPartCopy", "ListParts",
    "PutBucketEncryption", "PutBucketCors", "PutBucketLifecycleConfiguration",
}
CLASS_B = {
    "HeadBucket", "HeadObject", "GetObject", "UsageSummary", "GetBucketEncryption",
    "GetBucketLocation", "GetBucketCors", "GetBucketLifecycleConfiguration",
}
FREE = {"DeleteObject", "DeleteBucket", "AbortMultipartUpload"}


class Prices(NamedTuple):
    storage_gb_month: float
    class_a_million: float
    class_b_million: float
    free_storage_gb_month: float
    free_class_a: int
    free_class_b: int


def gb_months(daily_peak_bytes):
    """GB-months from each day's peak stored bytes (all buckets summed)."""
    return sum(daily_peak_bytes.values()) / GB / BILLING_DAYS


def classify(ops_by_action):
    """Sum request counts into billing classes. Unlisted actions land in `unknown`."""
    classes = {"a": 0, "b": 0, "free": 0, "unknown": 0}
    for action, count in ops_by_action.items():
        if action in CLASS_A:
            classes["a"] += count
        elif action in CLASS_B:
            classes["b"] += count
        elif action in FREE:
            classes["free"] += count
        else:
            classes["unknown"] += count
    return classes


def cost(gbm, classes, prices):
    """Estimated USD charge after the free tier."""
    storage = max(0.0, gbm - prices.free_storage_gb_month) * prices.storage_gb_month
    class_a = max(0, classes["a"] - prices.free_class_a) / 1e6 * prices.class_a_million
    class_b = max(0, classes["b"] - prices.free_class_b) / 1e6 * prices.class_b_million
    return storage + class_a + class_b


def render(success, now, gbm=None, stored_bytes=None, classes=None, cost_usd=None):
    lines = []

    def metric(name, help_text, samples):
        lines.append(f"# HELP {name} {help_text}")
        lines.append(f"# TYPE {name} gauge")
        for labels, value in samples:
            lines.append(f"{name}{labels} {value:g}" if isinstance(value, float)
                         else f"{name}{labels} {value}")

    metric("cloudflare_r2_usage_success", "Whether the last R2 analytics query succeeded.",
           [("", success)])
    metric("cloudflare_r2_usage_timestamp_seconds", "Unix time of the last completed run.",
           [("", now)])
    if success:
        metric("cloudflare_r2_cost_usd",
               "Estimated R2 charge for the current calendar month to date, after the free tier.",
               [("", round(cost_usd, 4))])
        metric("cloudflare_r2_storage_gb_months", "Storage GB-months accrued this month.",
               [("", round(gbm, 4))])
        metric("cloudflare_r2_storage_bytes", "Stored bytes on the latest day, all buckets.",
               [("", int(stored_bytes))])
        metric("cloudflare_r2_operations", "Requests this month by billing class.",
               [(f'{{class="{k}"}}', v) for k, v in classes.items()])
    return "\n".join(lines) + "\n"


QUERY = """
query($account: String!, $start: Date!, $end: Date!) {
  viewer {
    accounts(filter: {accountTag: $account}) {
      storage: r2StorageAdaptiveGroups(limit: 10000, filter: {date_geq: $start, date_leq: $end}) {
        max { payloadSize metadataSize }
        dimensions { date bucketName }
      }
      operations: r2OperationsAdaptiveGroups(limit: 10000, filter: {date_geq: $start, date_leq: $end}) {
        sum { requests }
        dimensions { actionType }
      }
    }
  }
}
"""


def fetch(account, token, today):
    start = today.replace(day=1)
    end = today.replace(day=calendar.monthrange(today.year, today.month)[1])
    body = json.dumps({"query": QUERY, "variables": {
        "account": account, "start": start.isoformat(), "end": end.isoformat()}}).encode()
    req = urllib.request.Request(GRAPHQL, data=body, headers={
        "Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        payload = json.load(resp)
    if payload.get("errors"):
        raise RuntimeError(payload["errors"][0].get("message", "GraphQL error"))
    acct = payload["data"]["viewer"]["accounts"][0]

    daily = {}
    for row in acct["storage"]:
        day = row["dimensions"]["date"]
        daily[day] = daily.get(day, 0) + row["max"]["payloadSize"] + row["max"]["metadataSize"]
    ops = {}
    for row in acct["operations"]:
        action = row["dimensions"]["actionType"]
        ops[action] = ops.get(action, 0) + row["sum"]["requests"]
    return daily, ops


def write(text):
    # Temp file then rename: the collector may read the directory at any moment.
    tmp = f"{OUT}.{os.getpid()}"
    with open(tmp, "w") as f:
        f.write(text)
    os.chmod(tmp, 0o644)
    os.replace(tmp, OUT)


def main():
    env = os.environ
    prices = Prices(
        storage_gb_month=float(env["R2_PRICE_STORAGE_GB_MONTH"]),
        class_a_million=float(env["R2_PRICE_CLASS_A_MILLION"]),
        class_b_million=float(env["R2_PRICE_CLASS_B_MILLION"]),
        free_storage_gb_month=float(env["R2_FREE_STORAGE_GB_MONTH"]),
        free_class_a=int(env["R2_FREE_CLASS_A"]),
        free_class_b=int(env["R2_FREE_CLASS_B"]),
    )
    now = int(time.time())
    try:
        daily, ops = fetch(env["CLOUDFLARE_ACCOUNT_ID"], env["CLOUDFLARE_API_TOKEN"],
                           datetime.datetime.now(datetime.timezone.utc).date())
    except Exception as exc:  # noqa: BLE001 - any failure is reported as success=0
        print(f"R2 analytics query failed: {exc}", file=sys.stderr)
        write(render(success=0, now=now))
        return 1
    gbm = gb_months(daily)
    classes = classify(ops)
    stored = daily[max(daily)] if daily else 0
    write(render(success=1, now=now, gbm=gbm, stored_bytes=stored, classes=classes,
                 cost_usd=cost(gbm, classes, prices)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
