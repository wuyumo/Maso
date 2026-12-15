"""Preview (default) or record one manually matched US sale. Never initiates a payout."""
import argparse
import csv
import hashlib
import io
import json
import re
import subprocess
import sys
from decimal import Decimal
from pathlib import Path

ENDPOINT = "https://masso-partners.wuyumo.workers.dev/api/admin/settle"
SERVICE = "Masso Partners production settlement"


def cents(value):
    amount = Decimal(value)
    if not amount.is_finite() or amount <= 0 or amount * 100 != (amount * 100).to_integral_value():
        raise ValueError("Expected positive whole USD cents")
    return int(amount * 100)


def prepare(report, line, original, transaction):
    raw = report.read_bytes()
    rows = list(csv.DictReader(io.StringIO(raw.decode("utf-8-sig")), delimiter="\t"))
    if not 2 <= line <= len(rows) + 1:
        raise ValueError("Choose a data row (header is line 1)")
    row = rows[line - 2]
    if not all(re.fullmatch(r"[0-9]+", value) for value in (original, transaction)):
        raise ValueError("Expected Apple transaction IDs")
    if (row["Country of Sale"], row["Partner Share Currency"], row["Customer Currency"],
        row["Sale or Return"], row["Quantity"]) != ("US", "USD", "USD", "S", "1"):
        raise ValueError("Pilot requires a single US sale in USD")
    if row["SKU"] not in ("com.yumowu.maso.pro.yearly", "com.yumowu.maso.pro.monthly"):
        raise ValueError("Not a Masso subscription")
    if not all(row.get(k) for k in ("Start Date", "End Date", "Settlement Date", "Transaction Date")):
        raise ValueError("Missing reconciliation dates")
    net = cents(row["Partner Share"])
    gross = cents(row["Customer Price"])
    if cents(row["Extended Partner Share"]) != net or net > gross:
        raise ValueError("Inconsistent proceeds")
    if rows.count(row) != 1:
        raise ValueError("Duplicate report rows require manual investigation")
    fingerprint = hashlib.sha256(json.dumps(row, sort_keys=True).encode()).hexdigest()
    return dict(original=original, transaction=transaction, reference="apple-detail-" + fingerprint,
                netMinor=net, grossMinor=gross, currency="USD", product=row["SKU"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, help="Uncompressed All Countries or Regions (Detailed) TSV")
    parser.add_argument("line", type=int)
    parser.add_argument("original")
    parser.add_argument("transaction")
    parser.add_argument("--record-verified-match", action="store_true",
                        help="Confirm independent unique match to first paid sale and record eligibility")
    args = parser.parse_args()
    payload = prepare(args.report, args.line, args.original, args.transaction)
    payload["preview"] = not args.record_verified_match
    secret = subprocess.check_output(["security", "find-generic-password", "-s", SERVICE,
                                      "-a", "settlement-admin", "-w"], text=True).strip()
    # Supply authorization on stdin, never in the process list or shell history.
    if not re.fullmatch(r"[A-Za-z0-9_-]{40,}", secret):
        raise ValueError("Unexpected Keychain credential")
    config = f'header = "Authorization: Bearer {secret}"\n'
    result = subprocess.run(["curl", "-sS", "--max-time", "20", "--config", "-", "-H",
                             "Content-Type: application/json", "--data-binary", json.dumps(payload),
                             "-w", "\n%{http_code}", ENDPOINT], input=config, capture_output=True,
                            text=True, check=True)
    response, status = result.stdout.rsplit("\n", 1)
    print(response)
    return 0 if status == "200" else 1


if __name__ == "__main__":
    sys.exit(main())
