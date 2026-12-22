# Review instructions

Always Important, because a user can't undo it or wouldn't know:

- Someone's jobs, rulings, lists or sign-ins lost, overwritten or mixed between jobs.
- Claude given more than the screenshot: wider `ClaudeCLI.arguments`, another `--add-dir`, more tools.
- A paid call nobody asked for, or an agent's inspection not counted against `Job.agentScreens`.
- The MCP server able to dismiss a snag, set house rules, or write outside the inbox and requests folders.
- A released copy that can't update itself: `Updater`, `UpdatePolicy`, `appcast.xml`, signing.
- Snag capturing, keeping or sending something `PRIVACY.md` doesn't say.

How to report:

- Give a file and line for any claim about behaviour, and the steps that make it go wrong.
- If the same bug is in several places, list them all in one finding.
- A change in `SnagCore` without a test is a finding. So is a colour or font outside `Theme.swift`.
- Skip what `scripts/check.sh` covers, `site/package-lock.json`, and signatures in `appcast.xml`.
- Style and naming are nits: five at most. On a second look, review only what changed since the first.
