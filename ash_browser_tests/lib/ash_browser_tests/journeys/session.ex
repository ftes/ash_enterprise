defmodule AshBrowserTests.Journeys.Session do
  @moduledoc """
  A signed-in session for one persona on one app, as a session provider answers
  it (`AshBrowserTests.Journeys.SessionProvider`): the cookies and the
  `localStorage` entries the persona's browser context needs to be signed in,
  and when they stop working.

      %AshBrowserTests.Journeys.Session{
        cookies: [%{name: "app_session", value: "…", domain: "app.test", path: "/"}],
        local_storage: [%{origin: "https://app.test", name: "auth", value: "…"}],
        expires_at: ~U[2026-12-07 05:00:00Z]
      }

  A cookie names either a `:url` or a `:domain` (and an optional `:path`), and
  may say `:secure`, `:http_only`, `:same_site` (`"Strict"`, `"Lax"` or
  `"None"`) and `:expires` (Unix seconds), as Playwright takes cookies. A
  `localStorage` entry names the origin it belongs to.

  Every value is a secret. `inspect/1` shows how many there are and when they
  expire, never what they are, and `secrets/1` lists them for a runner to scrub
  from anything it writes (`AshBrowserTests.Journeys.Secrets`).
  """

  @enforce_keys [:expires_at]
  defstruct cookies: [], local_storage: [], expires_at: nil

  @type cookie :: %{
          required(:name) => String.t(),
          required(:value) => String.t(),
          optional(:url) => String.t(),
          optional(:domain) => String.t(),
          optional(:path) => String.t(),
          optional(:secure) => boolean(),
          optional(:http_only) => boolean(),
          optional(:same_site) => String.t(),
          optional(:expires) => number()
        }

  @type entry :: %{origin: String.t(), name: String.t(), value: String.t()}

  @type t :: %__MODULE__{
          cookies: [cookie()],
          local_storage: [entry()],
          expires_at: DateTime.t()
        }

  @cookie_keys [:name, :value, :url, :domain, :path, :secure, :http_only, :same_site, :expires]
  @same_site ~w(Strict Lax None)

  # The shortest string inside a JSON value that is scrubbed on its own: shorter
  # ones (`true`, a small id) would scrub ordinary words.
  @min_secret 8

  @doc """
  Checks a session a provider answered: `{:ok, session}`, or `{:error, reason}`
  naming what is wrong and never a value. At least one cookie or entry, each of
  the shape above, and an `expires_at` that is a `DateTime`.
  """
  @spec check(term()) :: {:ok, t()} | {:error, String.t()}
  def check(
        %__MODULE__{cookies: cookies, local_storage: entries, expires_at: expires_at} = session
      ) do
    problems =
      List.wrap(list_problem(cookies, "cookies")) ++
        List.wrap(list_problem(entries, "local_storage")) ++
        if(is_list(cookies),
          do: cookies |> Enum.with_index() |> Enum.flat_map(&cookie_problems/1),
          else: []
        ) ++
        if(is_list(entries),
          do: entries |> Enum.with_index() |> Enum.flat_map(&entry_problems/1),
          else: []
        ) ++
        if(match?(%DateTime{}, expires_at), do: [], else: ["expires_at is not a DateTime"]) ++
        if(cookies == [] and entries == [],
          do: ["it holds no cookie and no localStorage entry"],
          else: []
        )

    case problems do
      [] -> {:ok, session}
      problems -> {:error, "the session is not usable: " <> Enum.join(problems, "; ")}
    end
  end

  def check(_other), do: {:error, "the answer is not an #{inspect(__MODULE__)}"}

  defp list_problem(list, _key) when is_list(list), do: nil
  defp list_problem(_other, key), do: "#{key} is not a list"

  defp cookie_problems({%{} = cookie, index}) do
    where = "cookie #{index}"
    unknown = Map.keys(cookie) -- @cookie_keys

    [
      unknown != [] && "#{where} has unknown keys #{inspect(unknown)}",
      not text?(cookie[:name]) && "#{where} has no name",
      not is_binary(cookie[:value]) && "#{where} has no value",
      not (text?(cookie[:url]) or text?(cookie[:domain])) && "#{where} names no url or domain",
      (Map.has_key?(cookie, :same_site) and cookie.same_site not in @same_site) &&
        "#{where}: same_site is one of #{Enum.join(@same_site, ", ")}"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp cookie_problems({_other, index}), do: ["cookie #{index} is not a map"]

  defp entry_problems({%{origin: origin, name: name, value: value} = entry, index}) do
    where = "localStorage entry #{index}"

    [
      map_size(entry) != 3 && "#{where} has keys other than origin, name and value",
      not origin?(origin) && "#{where}: its origin is not a scheme, host and port",
      not text?(name) && "#{where} has no name",
      not is_binary(value) && "#{where} has no value"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp entry_problems({_other, index}),
    do: ["localStorage entry #{index} is not a map of origin, name and value"]

  defp text?(value), do: is_binary(value) and value != ""

  defp origin?(origin) when is_binary(origin) do
    match?(
      %URI{scheme: scheme, host: host, path: path, query: nil}
      when scheme in ["http", "https"] and is_binary(host) and path in [nil, "", "/"],
      URI.parse(origin)
    )
  end

  defp origin?(_other), do: false

  @doc """
  Whether `session` is expired at `now`, or will be within `margin_ms`: a
  runner asks its provider again rather than use it.
  """
  @spec stale?(t(), DateTime.t(), non_neg_integer()) :: boolean()
  def stale?(%__MODULE__{expires_at: expires_at}, now, margin_ms) do
    DateTime.compare(DateTime.add(now, margin_ms, :millisecond), expires_at) != :lt
  end

  @doc """
  Every secret `session` holds, longest first: each cookie and entry value, and
  each string of #{@min_secret} characters or more inside a value that is JSON
  (a token kept inside a stored object, say).
  """
  @spec secrets(t()) :: [String.t()]
  def secrets(%__MODULE__{cookies: cookies, local_storage: entries}) do
    values = Enum.map(cookies, & &1.value) ++ Enum.map(entries, & &1.value)

    values
    |> Enum.flat_map(&[&1 | inner(&1)])
    |> Enum.filter(&(is_binary(&1) and String.length(&1) >= @min_secret))
    |> Enum.uniq()
    |> Enum.sort_by(&(-byte_size(&1)))
  end

  defp inner(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_map(decoded) or is_list(decoded) -> strings(decoded)
      _not_json -> []
    end
  end

  defp strings(%{} = map), do: Enum.flat_map(map, fn {_key, value} -> strings(value) end)
  defp strings(list) when is_list(list), do: Enum.flat_map(list, &strings/1)
  defp strings(text) when is_binary(text), do: [text]
  defp strings(_other), do: []

  # Sets a session's localStorage entries on a page of their origin, unless a
  # later install already has: scripts added to a context run in no set order,
  # so each carries the order it was installed in.
  @storage_script """
  (() => {
    const order = __ORDER__
    const entries = (__ENTRIES__)[location.origin]
    if (!entries) return
    if ((window.__ashJourneySession || 0) > order) return
    window.__ashJourneySession = order
    for (const [name, value] of entries) localStorage.setItem(name, value)
  })()
  """

  @doc """
  Installs `session` into the browser context of `conn`: its cookies, and its
  `localStorage` entries on every page of their origins from now on and on the
  page already open there. A later install of the same names wins. Raises when
  the browser refuses it, with a message that holds no value.
  """
  @spec install!(struct(), t()) :: :ok
  def install!(conn, %__MODULE__{} = session) do
    context_id = Fluffy.unwrap_and_return(conn, &Playwright.Page.context/1)

    if session.cookies != [] do
      case Playwright.BrowserContext.add_cookies(
             context_id,
             session.cookies
           ) do
        :ok -> :ok
        _refused -> raise "the browser refused the session's #{length(session.cookies)} cookie(s)"
      end
    end

    if session.local_storage != [] do
      entries =
        session.local_storage
        |> Enum.group_by(& &1.origin, &[&1.name, &1.value])

      source =
        @storage_script
        |> String.replace(
          "__ORDER__",
          Integer.to_string(System.unique_integer([:positive, :monotonic]))
        )
        |> String.replace("__ENTRIES__", Jason.encode!(entries))

      case Playwright.BrowserContext.add_init_script(
             context_id,
             source
           ) do
        {:ok, _} -> :ok
        _refused -> raise "the browser refused the session's localStorage entries"
      end

      # The page already open on one of the origins gets them now, too.
      frame_id = AshBrowserTests.Settle.ids(conn).frame_id
      _ = Playwright.Frame.evaluate(frame_id, source)
    end

    :ok
  catch
    :exit, _closed -> raise "the browser context closed while the session was installed"
  end

  defimpl Inspect do
    def inspect(session, _opts) do
      "#AshBrowserTests.Journeys.Session<#{length(session.cookies)} cookie(s), " <>
        "#{length(session.local_storage)} localStorage entr(ies), expires " <>
        "#{if session.expires_at, do: DateTime.to_iso8601(session.expires_at), else: "nil"}, " <>
        "values redacted>"
    end
  end
end
