# Runbook: operated journey runs

An operated run walks a journey in a real browser against a running deployment, as that deployment's own people
would, and the deployment records it as evidence for the controls the journey names. The deployment proves the run
and dates it; the runner only drives the browser (ADR 0086, amendment of 2026-12-02). This page covers preparing a
deployment for it, running it once, and running it on a schedule.

| Piece | What it is |
|---|---|
| The operated tenant | the organization `journeys` (`AshEnterprise.Journeys.OperatedTenant`): its own people, packs and key, and nobody else's |
| `mix ash_enterprise.journeys.operated.prepare` | creates what that tenant is missing, idempotently, and writes the credentials file |
| The credentials file | the administrator persona's API key and each persona's password, mode 0600, the only copy |
| `POST /api/journeys/operated/runs` and `.../runs/:id/finish` | begin and finish a run (`AshEnterpriseWeb.OperatedRunController`) |
| `mix ash_browser_tests.operated` | the runner: walks one journey in one locale and hands the deployment the manifest |

## What the deployment needs

- **`DEPLOYMENT_COMMIT`**, the commit it runs, 40 hex characters. A deployment that names none refuses to begin a run,
  and a run finished after the deployment moved to another commit is refused.
- **The operated tenant, prepared.** On the deployment's host, as the user the release runs as:

      mix ash_enterprise.journeys.operated.prepare --credentials /path/to/journeys-credentials.json

  It prints one line for each thing it created, or that nothing was missing. Running it again changes nothing. It
  writes only to the `journeys` organization, never chooses among other tenants, and refuses if one of its addresses
  (`journeys-<name>@example.com`) already belongs to a person in another tenant. A tenant that exists without its
  credentials file is refused: restore the file rather than mint new passwords. It issues a new key only when the live
  one has 14 days or fewer left, and revokes the older ones; the file is rewritten only when what it holds changed.
- **The packs, published.** Prepare installs the packs the journeys need as drafts. Publishing them is a person's act:
  sign in as the tenant's administrator (`journeys-admin@example.com`, the password is in the credentials file),
  publish each process, then each recipe. Until then a journey that expects a process task is refused at finish.

## Running it once

From a checkout at the commit the deployment runs, on a machine that can reach it:

    JOURNEYS_CREDENTIALS_FILE=/path/to/journeys-credentials.json \
    JOURNEYS_RUN_ID=operated-$(date -u +%Y%m%dT%H%M%SZ)-en \
      MIX_ENV=test mix ash_browser_tests.operated \
        --host AshEnterpriseWeb.E2E.JourneyHost \
        --base-url https://<host> \
        --journey revoke_a_leavers_access --locale en

The runner begins the run, signs each persona in through the sign-in form, walks the steps and finishes the run. It
exits 0 when the deployment recorded a pass, 1 for a recorded failure and 2 when the run errored or the deployment
refused it; the refusal's reasons are printed and kept on the run.

Exit 1 means only that the run reached the deployment's verdict and was judged failed. Anything else that goes wrong
is 2, with a one-line reason on stderr: a raise, exit or throw before the run begins (no Playwright in `./assets`, bad
options, a missing or unreadable credentials file, an unreachable base URL) or after it begins. A run already open at
the deployment is left for the deployment to expire. A scheduler can therefore read 1 as a result and 2 as an outage.

| The deployment answers | When |
|---|---|
| 401 | no key, or a key that is unknown, expired, revoked or owned by a deactivated person |
| 422 at begin | not the operated tenant, not its administrator persona, a journey this deployment does not run operated, another declaration or version, an unprepared binding, another run still open in the operated tenant (any journey or locale, begun less than 30 minutes ago), or no `DEPLOYMENT_COMMIT` |
| 422 at finish | the run was already finished, or the caller is not the administrator persona that began it |
| 200 at finish, `refused` | finished after 30 minutes, another commit, journey, locale, version, declaration or environment, a step this deployment has no way to prove, a pass that is not the first attempt of its journey and locale that UTC day, or a run the evidence sink refuses |
| 200 at finish, `failed` | a step the deployment's records do not show as declared (no row, a row by someone else, another correlation id, out of order, a door that did not admit or refuse the persona), or a task or record not as declared; whatever the runner reported, unless it reported an error and the records only stop short |

## What it records

Begin closes, as errored, any run left open for more than 30 minutes, records the deployment's clock, the commit, and
the account of each persona and binding, and activates again the leaver a previous run deactivated. Only one run is
open in the operated tenant at a time, and the database holds it to that: one walk proves one run.

Finish proves every step from the central audit log, between begin and finish, one correlation id per step, in the
declared order:

- a step that acts: rows of the step's action on its record, by the step's persona and nobody else;
- a persona's first step that acts on nothing: the persona's admission at a sign-in door;
- a step that expects the sign-in page: the session door refusing the persona's ended session.

It reads each expected process task as it stands at finish, after one trigger sweep, and each expected record as it is
then. The deployment advances its processes through Oban, a few seconds after they start, so before judging, the
finish waits (at most `:operated_run_settle_ms`, 30 seconds by default) while an expected task's process is still on
its way: no instance yet, or a running instance that has not reached the task. A task found in any state, or an
instance that stopped before it, is judged at once; what is still not there at the deadline fails the run. A finish
that expects a task can therefore take up to that long to answer. The verdict is the deployment's: a step its records contradict, or do not show, fails the run whatever the runner
reported. A pass counts only as the first attempt of its journey and locale that UTC day on the deployment's clock; a
later one is refused. A failure is recorded on any attempt.

- **Passed:** evidence for each control the journey names, dated at the deployment's finish time, with the manifest as
  the deployment completed it (its clock, each step's correlation id, the tasks it found). Its class is
  `EvidenceSink.environment_class(:operated, class)`: `:production` only in an audited deployment.
  It also resolves the finding an earlier failure in the same class of environment filed.
- **Failed:** a `:noncompliant` finding for each control, at the grain of the journey, locale and class.
- **Errored:** nothing; the run keeps the errors.
- **Refused:** nothing; the run keeps the reasons.

Each run is an `AshEnterprise.Journeys.OperatedRun` row in the operated tenant, readable by its administrator.

## On a schedule

Run each locale as its own job, once a day or as often as the controls' freshness needs, from a host that has a
checkout at the deployed commit, the browser the journeys lock pins, and the credentials file:

- Give every run its own `JOURNEYS_RUN_ID` (a timestamp and the locale). A second run with one id at one commit is a
  retry, and a passing retry is never evidence.
- Move the checkout to the deployed commit before each run, after a deploy, or the deployment refuses the run.
- Run prepare after each deploy as well: it changes nothing when nothing is missing, and rotates the key before it
  expires.
- Run one journey and locale at a time: a run refuses to begin while another run in the tenant is open.
- A failed or errored run makes that day's later passes of its journey and locale refusals; the next day's first run
  is evidence again.
- Keep the credentials file readable only by the user the job runs as, and never print it; the runner redacts every
  secret in it from what it reports.
- Treat exit 2 as a page for a person: the run reached no verdict, so the control got no fresher.

A host's own scheduler units and wrapper scripts belong with that host's operations, not in this repository.
