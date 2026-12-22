defmodule Mix.Tasks.AshEnterprise.PackageRefsTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.AshEnterprise.PackageRefs

  @old_a String.duplicate("a", 40)
  @old_b String.duplicate("b", 40)
  @new_a String.duplicate("1", 40)
  @new_f String.duplicate("2", 40)
  @fork_ref String.duplicate("f", 40)

  # Laid out as docs/packages.json is: one field per line, rows with lists but
  # no nested objects.
  @file_text """
  {
    "$comment": ["Each ref is the commit mix.lock pins."],
    "packages": [
      {
        "name": "pkg_a",
        "builds_on": [
          "pkg_b"
        ],
        "ref": "#{@old_a}",
        "version": "0.1.0"
      },
      {
        "name": "pkg_b",
        "ref": "#{@old_b}",
        "version": "0.2.0"
      },
      {
        "name": "local_pkg",
        "declared": "path",
        "ref": null
      }
    ],
    "forks": [
      {
        "name": "forked",
        "ref": "#{@fork_ref}"
      }
    ],
    "overrides": []
  }
  """

  test "lock_refs reads the commit of each of our own git dependencies, and nothing else" do
    lock = %{
      pkg_a: {:git, "https://github.com/lukegalea/pkg_a.git", @new_a, []},
      forked: {:git, "https://github.com/lukegalea/forked.git", @new_f, [branch: "fix"]},
      upstream: {:git, "https://github.com/someone-else/upstream.git", @old_b, []},
      jason: {:hex, :jason, "1.4.4", "hash", [:mix], [], "hexpm", "hash"}
    }

    assert PackageRefs.lock_refs(lock) == %{"pkg_a" => @new_a, "forked" => @new_f}
  end

  test "moves the refs that changed, in packages and forks, and nothing else" do
    refs = %{"pkg_a" => @new_a, "pkg_b" => @old_b, "forked" => @new_f}

    {:ok, synced, changes} = PackageRefs.sync(@file_text, refs)

    assert changes == [{"pkg_a", @old_a, @new_a}, {"forked", @fork_ref, @new_f}]

    expected =
      @file_text
      |> String.replace(@old_a, @new_a)
      |> String.replace(@fork_ref, @new_f)

    assert synced == expected
  end

  test "a file that already matches comes back byte for byte" do
    refs = %{"pkg_a" => @old_a, "pkg_b" => @old_b, "forked" => @fork_ref}
    assert PackageRefs.sync(@file_text, refs) == {:ok, @file_text, []}
  end

  test "a row the lock does not know, or a path package, is left alone" do
    {:ok, synced, changes} = PackageRefs.sync(@file_text, %{"elsewhere" => @new_a})
    assert changes == []
    assert synced == @file_text
  end

  test "two rows on the same commit each move only their own ref" do
    text = String.replace(@file_text, @old_b, @old_a)

    {:ok, synced, changes} = PackageRefs.sync(text, %{"pkg_b" => @new_a})

    assert changes == [{"pkg_b", @old_a, @new_a}]
    assert synced |> Jason.decode!() |> get_in(["packages", Access.at(0), "ref"]) == @old_a
    assert synced |> Jason.decode!() |> get_in(["packages", Access.at(1), "ref"]) == @new_a
  end

  test "a row whose ref comes before its name is refused, not guessed at" do
    text =
      String.replace(
        @file_text,
        ~s("name": "pkg_b",\n      "ref": "#{@old_b}"),
        ~s("ref": "#{@old_b}",\n      "name": "pkg_b")
      )

    assert_raise Mix.Error, ~r/could not find the ref line of pkg_b/, fn ->
      PackageRefs.sync(text, %{"pkg_b" => @new_a})
    end
  end

  test "the committed file matches the committed lock" do
    refs = "mix.lock" |> Mix.Dep.Lock.read() |> PackageRefs.lock_refs()
    text = File.read!("docs/packages.json")

    assert {:ok, ^text, []} = PackageRefs.sync(text, refs),
           "docs/packages.json is behind mix.lock: run `mix ash_enterprise.package_refs`"
  end
end
