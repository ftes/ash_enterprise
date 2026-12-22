defmodule AshEnterprise.Governance.GeneratedJSON do
  @moduledoc """
  The one writer behind this application's generated JSON files
  (`docs/data-inventory.json`, `docs/ontology.json`).

  A generated file is a projection of the compiled declarations, so it is only
  useful when two builds of the same code produce the same bytes and CI can
  say whether a committed file is what the code would write now. Both
  properties live here, once:

    * `encode/2` writes pretty JSON with a caller-supplied key order, then
      sorts every other key, so declaration order never moves the file;
    * `digest/1` is the `sha256:` of the canonical form (keys sorted, no
      insignificant whitespace) of the same data, which is the number a
      consumer compares across builds;
    * `check!/3` is the `--check` verdict: it fails when the committed file
      differs from what the declarations render, naming the task that
      regenerates it.

  The key order is a per-file presentation choice, never semantics. Each
  generator passes its own and this module keeps the rest sorted.
  """

  # Sobelow reads `@sobelow_skip` out of the source AST, so nothing in the
  # compiled module ever consults it and Elixir reports it as "set but never
  # used" -- which `--warnings-as-errors` turns into a failed build. Persisting
  # it writes the value into the beam's attribute chunk, which counts as a use.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @doc """
  Encodes `document` as pretty JSON with keys ranked by `key_order` first and
  every unranked key alphabetical, so the file is byte-stable.
  """
  @spec encode(map(), [String.t()]) :: String.t()
  def encode(document, key_order \\ []), do: AshOntology.Document.encode(document, key_order)

  @doc """
  Canonical JSON of `document`: keys sorted alphabetically at every depth and
  no insignificant whitespace. This is the form `digest/1` hashes.
  """
  @spec canonical(term()) :: String.t()
  def canonical(document), do: AshOntology.Document.canonical(document)

  @doc """
  The digest of `document`, as `"sha256:"` and the lowercase hex of the
  SHA-256 of its canonical form.
  """
  @spec digest(term()) :: String.t()
  def digest(document), do: AshOntology.Document.digest(document)

  @doc """
  Fails unless `path` holds exactly `content`.

  `regenerate` is the command a reader runs, so the message says how to fix
  the drift rather than only that it exists. The drift report — where the two
  sides disagree, by path, and the digest of each side — is the
  `AshOntology.Document.drift_report/2` the ontology overlay's writer ships.
  """
  # `path` is the task's own module attribute (`docs/ontology.json`,
  # `docs/data-inventory.json`) or a test's tmp file — a path the operator or
  # the test chose, never request input.
  @sobelow_skip ["Traversal.FileModule"]
  @spec check!(Path.t(), String.t(), String.t()) :: :ok
  def check!(path, content, regenerate) do
    committed = if File.exists?(path), do: File.read!(path)

    if committed == content do
      Mix.shell().info("#{path} is current.")
    else
      Mix.shell().error("""

      #{path} is out of date with the declarations it is generated from.

      #{AshOntology.Document.drift_report(committed, content)}
      Run `#{regenerate}` and commit the result.
      """)

      exit({:shutdown, 1})
    end
  end
end
