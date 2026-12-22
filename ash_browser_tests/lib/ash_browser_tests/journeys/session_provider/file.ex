defmodule AshBrowserTests.Journeys.SessionProvider.File do
  @moduledoc """
  A session provider (`AshBrowserTests.Journeys.SessionProvider`) that reads a
  persona's session from a JSON file, written by tooling outside the run (a
  script that mints a session for a persona, say). It is read again each time
  the runner asks, so a session minted afresh since the last read is picked up.

      session: {AshBrowserTests.Journeys.SessionProvider.File, path: "tmp/sessions/{persona}.json"}

  `:path` is the file, relative to the working directory or absolute; `{persona}`
  in it is the persona's name. The file must be readable by its owner only (mode
  `0600` or tighter), and its folder writable by its owner only (`0700` is
  usual): a file its group or anyone else can read, or that they could replace,
  is refused, not read.

  The file is a Playwright storage state (what `browserContext.storageState()`
  writes) with a few keys of its own beside it: when the session expires, and
  optionally the format it is in, whom it is for, and when it was minted:

      {
        "schema": "journey-session/1",
        "persona": "admin",
        "origin": "https://app.test",
        "minted_at": "2026-12-07T04:00:00Z",
        "expires_at": "2026-12-07T05:00:00Z",
        "cookies": [
          {"name": "app_session", "value": "…", "domain": "app.test", "path": "/",
           "secure": true, "httpOnly": true, "sameSite": "Lax"}
        ],
        "origins": [
          {"origin": "https://app.test", "localStorage": [{"name": "auth", "value": "…"}]}
        ]
      }

  `expires_at` is an ISO 8601 time with an offset, or Unix seconds; a session
  already past it is expired, never used. `schema`, when given, must be
  `"journey-session/1"`: a file in a format this provider
  does not know is refused rather than guessed at. `persona`, when given, must be
  the persona asked for, so one persona is never signed in as another.
  `origin` and `minted_at` are for the reader; `minted_at`, when given, is an ISO
  8601 time.

  A cookie names a `url` or a `domain`, and may give `path`, `secure`,
  `httpOnly`, `sameSite` and `expires` (Unix seconds, `-1` for a cookie that
  lasts the browser session), as a storage state writes them. `localStorage`
  entries may also be given flat, as `"local_storage": [{"origin", "name",
  "value"}]`. Either list may be empty or left out, not both. Every cookie and
  entry value is a secret, and so is every string inside a value that is JSON
  (`AshBrowserTests.Journeys.Session.secrets/1`): the runner scrubs them from
  everything it writes.

  An error names the file and what is wrong with it, never a value in it.
  """

  @schemas ["journey-session/1"]

  @behaviour AshBrowserTests.Journeys.SessionProvider

  import Bitwise

  alias AshBrowserTests.Journeys.Session

  @impl true
  def session(persona, opts) do
    path = path!(opts, persona.name)

    with :ok <- private_folder(path),
         :ok <- private(path),
         {:ok, bytes} <- read(path),
         {:ok, json} <- decode(bytes, path),
         :ok <- schema(json["schema"], path),
         :ok <- persona(json["persona"], persona.name, path),
         :ok <- minted_at(json["minted_at"], path),
         {:ok, session} <- build(json, path) do
      case Session.check(session) do
        {:ok, session} -> {:ok, session}
        {:error, reason} -> {:error, "#{path}: #{reason}"}
      end
    end
  end

  defp path!(opts, persona) do
    case Keyword.fetch(opts, :path) do
      {:ok, path} when is_binary(path) and path != "" ->
        path |> String.replace("{persona}", to_string(persona)) |> Path.expand()

      _missing ->
        raise ArgumentError, "#{inspect(__MODULE__)} needs `path:`, the session file"
    end
  end

  defp private_folder(path) do
    folder = Path.dirname(path)

    case File.stat(folder) do
      {:ok, %File.Stat{type: :directory, mode: mode}} when (mode &&& 0o022) == 0 ->
        :ok

      {:ok, %File.Stat{type: :directory, mode: mode}} ->
        {:error,
         "the session file's folder #{folder} can be written by others (mode " <>
           "#{Integer.to_string(mode &&& 0o777, 8)}); it must be 0700"}

      _missing ->
        {:error, "the session file's folder #{folder} cannot be read"}
    end
  end

  defp schema(nil, _path), do: :ok
  defp schema(schema, _path) when schema in @schemas, do: :ok

  defp schema(schema, path) when is_binary(schema) and byte_size(schema) <= 64,
    do:
      {:error,
       "the session file #{path} is in the format #{inspect(schema)}, which this " <>
         "provider does not know (it reads #{Enum.join(@schemas, ", ")})"}

  defp schema(_other, path),
    do: {:error, "the session file #{path} names a format that is not a short string"}

  defp persona(nil, _name, _path), do: :ok

  defp persona(given, name, path) when is_binary(given) do
    if given == to_string(name),
      do: :ok,
      else: {:error, "the session file #{path} is for another persona, not #{name}"}
  end

  defp persona(_other, _name, path),
    do: {:error, "the session file #{path}: persona is not a name"}

  defp minted_at(nil, _path), do: :ok

  defp minted_at(text, path) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, _at, _offset} -> :ok
      {:error, _reason} -> {:error, "the session file #{path}: minted_at is not an ISO 8601 time"}
    end
  end

  defp minted_at(_other, path),
    do: {:error, "the session file #{path}: minted_at is not an ISO 8601 time"}

  defp private(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} when (mode &&& 0o077) == 0 ->
        :ok

      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        {:error,
         "the session file #{path} can be read by others (mode " <>
           "#{Integer.to_string(mode &&& 0o777, 8)}); it must be 0600"}

      {:ok, %File.Stat{type: type}} ->
        {:error, "the session file #{path} is a #{type}, not a file"}

      {:error, reason} ->
        {:error, "the session file #{path} cannot be read (#{:file.format_error(reason)})"}
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, bytes} ->
        {:ok, bytes}

      {:error, reason} ->
        {:error, "the session file #{path} cannot be read (#{:file.format_error(reason)})"}
    end
  end

  # A decode error quotes the bytes it stopped at, which may be a value: it is
  # never passed on.
  defp decode(bytes, path) do
    case Jason.decode(bytes) do
      {:ok, %{} = json} -> {:ok, json}
      {:ok, _other} -> {:error, "the session file #{path} does not hold a JSON object"}
      {:error, _error} -> {:error, "the session file #{path} is not JSON"}
    end
  end

  defp build(json, path) do
    with {:ok, expires_at} <- expires_at(json["expires_at"], path),
         {:ok, cookies} <- list(json, "cookies", path, &cookie/1),
         {:ok, origins} <- list(json, "origins", path, &origin/1),
         {:ok, flat} <- list(json, "local_storage", path, &entry/1) do
      {:ok,
       %Session{
         cookies: cookies,
         local_storage: List.flatten(origins) ++ flat,
         expires_at: expires_at
       }}
    end
  end

  defp expires_at(seconds, _path) when is_integer(seconds),
    do: DateTime.from_unix(seconds)

  defp expires_at(text, path) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _offset} ->
        {:ok, at}

      {:error, _reason} ->
        {:error, "the session file #{path}: expires_at is not an ISO 8601 time"}
    end
  end

  defp expires_at(_other, path),
    do: {:error, "the session file #{path} has no expires_at (an ISO 8601 time or Unix seconds)"}

  defp list(json, key, path, fun) do
    case Map.get(json, key, []) do
      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reduce_while({:ok, []}, fn {item, index}, {:ok, acc} ->
          case fun.(item) do
            {:ok, value} ->
              {:cont, {:ok, [value | acc]}}

            :error ->
              {:halt, {:error, "the session file #{path}: #{key}[#{index}] is not of its shape"}}
          end
        end)
        |> then(fn
          {:ok, values} -> {:ok, Enum.reverse(values)}
          error -> error
        end)

      _other ->
        {:error, "the session file #{path}: #{key} is not a list"}
    end
  end

  @cookie_keys %{
    "name" => :name,
    "value" => :value,
    "url" => :url,
    "domain" => :domain,
    "path" => :path,
    "secure" => :secure,
    "httpOnly" => :http_only,
    "http_only" => :http_only,
    "sameSite" => :same_site,
    "same_site" => :same_site,
    "expires" => :expires
  }

  # Keys a storage state may write that a cookie being added does not take.
  @dropped_cookie_keys ["partitionKey", "_crHasCrossSiteAncestor"]

  defp cookie(%{} = cookie) do
    cookie = Map.drop(cookie, @dropped_cookie_keys)

    if Enum.all?(Map.keys(cookie), &Map.has_key?(@cookie_keys, &1)) do
      {:ok, Map.new(cookie, fn {key, value} -> {Map.fetch!(@cookie_keys, key), value} end)}
    else
      :error
    end
  end

  defp cookie(_other), do: :error

  defp origin(%{"origin" => origin, "localStorage" => entries} = map)
       when map_size(map) == 2 and is_list(entries) do
    entries
    |> Enum.map(fn
      %{"name" => name, "value" => value} = entry when map_size(entry) == 2 ->
        %{origin: origin, name: name, value: value}

      _other ->
        :error
    end)
    |> then(&if(:error in &1, do: :error, else: {:ok, &1}))
  end

  defp origin(_other), do: :error

  defp entry(%{"origin" => origin, "name" => name, "value" => value} = entry)
       when map_size(entry) == 3,
       do: {:ok, %{origin: origin, name: name, value: value}}

  defp entry(_other), do: :error
end
