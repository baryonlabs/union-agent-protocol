defmodule Uapg.Mobile.SchemaTest do
  use ExUnit.Case, async: true
  alias Uapg.Mobile.Schema

  @schema %{
    "type" => "object",
    "properties" => %{
      "title" => %{"type" => "string", "minLength" => 1, "maxLength" => 5},
      "count" => %{"type" => "integer", "minimum" => 0},
      "tags" => %{"type" => "array", "items" => %{"type" => "string"}, "maxItems" => 2},
      "kind" => %{"enum" => ["a", "b"]},
      "meta" => %{"type" => "object", "additionalProperties" => %{"type" => "number"}}
    },
    "required" => ["title"],
    "additionalProperties" => false
  }

  test "accepts valid input" do
    assert :ok =
             Schema.validate(@schema, %{
               "title" => "milk",
               "count" => 2,
               "tags" => ["x"],
               "kind" => "a",
               "meta" => %{"w" => 1.5}
             })
  end

  test "reports each violation with its path" do
    assert {:error, errs} =
             Schema.validate(@schema, %{
               "count" => -1,
               "tags" => ["x", 1, "z"],
               "kind" => "c",
               "meta" => %{"w" => "heavy"},
               "extra" => true
             })

    assert {"/title", :required} in errs
    assert {"/count", :minimum} in errs
    assert {"/tags", :max_items} in errs
    assert {"/tags/1", {:type, "string"}} in errs
    assert {"/kind", :enum} in errs
    assert {"/meta/w", {:type, "number"}} in errs
    assert {"/extra", :additional_property} in errs
  end

  test "a wrong top-level type is one error" do
    assert {:error, [{"", {:type, "object"}}]} = Schema.validate(@schema, "nope")
    assert {:error, [{"/title", :max_length}]} = Schema.validate(@schema, %{"title" => "toolong"})
  end
end
