defmodule AshBrowserTests.Journeys.SessionProvider do
  @moduledoc """
  Where a persona's signed-in session for an app comes from, when the app is not
  signed in by a page of its own: a session minted outside the run (by the
  app's own tooling, say) and handed to it.

  An app names its provider in `c:AshBrowserTests.Journeys.Host.app/1`:

      def app(:second),
        do: %{
          origin: "https://second.test",
          session: {AshBrowserTests.Journeys.SessionProvider.File, path: "tmp/sessions/{persona}.json"}
        }

  The runner asks the provider for each persona that walks the app when the run
  starts, installs what it answers into the persona's browser context (cookies,
  and `localStorage` entries on their origins), and asks again before a step
  whenever the session is expired or will be within the app's
  `:session_refresh_ms` (default 60 s). An expired session is never installed or
  kept: a provider that answers one errors the step that asked. So does a
  provider that answers `{:error, reason}`, or raises: a step never passes on a
  session it did not get.

  The app is then signed in by its provider only: `c:AshBrowserTests.Journeys.Host.sign_in/3`
  (the default app) and `c:AshJourneys.Persona.sign_in/3` (any other) are not
  called for it.

  A provider never writes a session anywhere, and its `reason` never holds a
  value. The runner scrubs every value it installed from the error messages,
  failure snapshots, HAR and manifests it writes
  (`AshBrowserTests.Journeys.Secrets`).

  `AshBrowserTests.Journeys.SessionProvider.File` reads a session from a file.
  """

  alias AshBrowserTests.Journeys.Session

  @typedoc """
  Who the session is for: the persona's name and role, the actor
  `c:AshJourneys.Persona.actor/3` returned for it, the app, and the journey's
  locale.
  """
  @type persona :: %{
          name: atom(),
          role: atom(),
          actor: term(),
          app: atom(),
          locale: String.t()
        }

  @doc """
  The session `persona` has on its app now, or `{:error, reason}`. `opts` are
  the provider's options from the app's `:session`.
  """
  @callback session(persona(), opts :: keyword()) :: {:ok, Session.t()} | {:error, String.t()}
end
