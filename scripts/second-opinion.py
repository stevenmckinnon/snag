#!/usr/bin/env python3
"""Would a second model, shown each snag the inspector raised, agree with the owner's rulings?

For every screen with rulings, Antigravity (`agy`) is shown the screenshot and the snags raised on it
(real and dismissed, not told which) and says which are real faults. Its answers are compared with
what the owner decided. One call per screen, on the owner's Antigravity account: ask before running.

    scripts/second-opinion.py [--model gemini-4-hydrogen-high] [--out DIR] [--limit N]

It only reads the rulings. Each call runs in an empty scratch folder holding a copy of the one
screenshot, so the model can't see the rulings or anything else. "He missed one" rulings are left
out: the question is whether it can filter what the inspector raised.
"""
import argparse, concurrent.futures, json, os, random, shutil, subprocess, sys, tempfile, time

SUPPORT = os.environ.get("SNAG_SUPPORT_DIR") or os.path.expanduser("~/Library/Application Support/Snag")
SCHEMA = json.dumps({"type": "object", "properties": {"verdicts": {"type": "array", "items": {
    "type": "object", "properties": {"n": {"type": "integer"}, "real": {"type": "boolean"}, "why": {"type": "string"}},
    "required": ["n", "real", "why"]}}}, "required": ["verdicts"]})


def prompt(snags, taste):
    listed = "\n".join(f"{i + 1}. {s}" for i, s in enumerate(snags))
    return f"""An inspector looked at the screenshot screen.png in this folder and listed the visual faults ("snags") below. Some are real faults the owner would send back to be fixed. Others are not: the inspector misread the screen, or the thing is deliberate, or it is content rather than interface, or it is too slight to matter.

Read screen.png. Look at nothing else. For each numbered snag, decide whether it is a real, visible fault in this image.

What this owner counts as a snag:
{taste}

Snags raised:
{listed}

Answer for every number. `real`: true if the owner should fix it, false if it should not have been raised. `why`: one short sentence."""


def ask(image, snags, taste, model):
    folder = tempfile.mkdtemp(prefix="snag-second-")
    try:
        shutil.copy(image, os.path.join(folder, "screen.png"))
        run = subprocess.run(["agy", "-p", prompt(snags, taste), "--output-format", "json", "--json-schema", SCHEMA,
                              "--mode", "plan", "--print-timeout", "240s", "--model", model],
                             cwd=folder, capture_output=True, text=True, timeout=300)
        reply = json.loads(run.stdout)
        return {v["n"]: v for v in reply["structured_output"]["verdicts"]}, reply.get("usage", {})
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def main():
    args = argparse.ArgumentParser()
    args.add_argument("--model", default="gemini-4-hydrogen-high")
    args.add_argument("--out")
    args.add_argument("--limit", type=int, help="only the first N screens")
    args = args.parse_args()

    rulings = [r for r in json.load(open(os.path.join(SUPPORT, "rulings/rulings.json"))) if r["verdict"] != "missed"]
    taste_file = os.path.join(SUPPORT, "taste.md")
    taste = open(taste_file).read().strip() if os.path.exists(taste_file) else "(the owner has written no rules)"
    screens = {}
    for r in rulings:
        screens.setdefault(r["image"], []).append(r)
    todo = sorted(screens.items())[: args.limit]
    random.seed(1)

    def one(item):
        image, ruled = item
        ruled = random.sample(ruled, len(ruled))
        said = [f'{r["title"]}: {r["detail"]}' if r["detail"] else r["title"] for r in ruled]
        try:
            verdicts, usage = ask(os.path.join(SUPPORT, "rulings/screens", image), said, taste, args.model)
        except Exception as problem:
            print(f"  {image}: failed ({problem})", file=sys.stderr)
            verdicts, usage = {}, {}
        return [{"image": image, "job": r["job"], "said": s, "owner": r["verdict"],
                 "second": None if i + 1 not in verdicts else ("real" if verdicts[i + 1]["real"] else "notASnag"),
                 "why": verdicts.get(i + 1, {}).get("why")} for i, (r, s) in enumerate(zip(ruled, said))], usage

    started = time.time()
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        done = list(pool.map(one, todo))
    rows = [row for rows, _ in done for row in rows]
    tokens = sum(u.get("total_tokens", 0) for _, u in done)

    judged = [r for r in rows if r["second"]]
    def count(owner, second): return sum(1 for r in judged if r["owner"] == owner and r["second"] == second)
    rr, rn, nr, nn = count("real", "real"), count("real", "notASnag"), count("notASnag", "real"), count("notASnag", "notASnag")
    lines = [f"# Second opinion: {args.model}", "",
             f"{len(judged)} of {len(rows)} snags judged on {len(todo)} screens, {int(time.time() - started)}s, {tokens} tokens.", "",
             "| Owner said | Second said real | Second said not a snag |", "| --- | --- | --- |",
             f"| Real ({rr + rn}) | {rr} | {rn} |", f"| Not a snag ({nr + nn}) | {nr} | {nn} |", "",
             f"Agreed with the owner on {rr + nn} of {len(judged)}. Calling everything real would score {rr + rn}.",
             f"As a filter it would hide {nn} of {nr + nn} dismissed snags and wrongly hide {rn} of {rr + rn} real ones.", "",
             "## Where it disagreed", ""]
    lines += [f'- Owner: {r["owner"]}, second: {r["second"]}. {r["said"]}\n  - {r["why"]}' for r in judged if r["owner"] != r["second"]]
    report = "\n".join(lines)
    print(report)
    if args.out:
        os.makedirs(args.out, exist_ok=True)
        open(os.path.join(args.out, "second-opinion.md"), "w").write(report + "\n")
        json.dump(rows, open(os.path.join(args.out, "second-opinion.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
