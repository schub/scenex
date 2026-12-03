defmodule Scenex.Authoring.ByKeyTest do
  use Scenex.DataCase, async: true

  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Authoring
  alias Scenex.Authoring.{ByKey, Document}

  setup do
    %{scenario: scenario_fixture(user_fixture())}
  end

  defp ok!(result) do
    assert {:ok, data} = result
    data
  end

  # A small scenario built only through ByKey: two values, two groups, a
  # label, an event and a vote.
  defp build!(scenario) do
    ok!(
      ByKey.upsert(scenario, "value", [
        %{"key" => "trust", "name" => %{"en" => "Trust"}, "min" => 0, "max" => 10},
        %{
          "key" => "mood",
          "name" => %{"en" => "Mood"},
          "input_scope" => "per_participant",
          "steps" => [%{"emoji" => "🙁"}, %{"emoji" => "🙂"}]
        }
      ])
    )

    ok!(
      ByKey.upsert(scenario, "group", [
        %{"key" => "Gov", "name" => %{"en" => "Government"}, "initial_values" => %{"trust" => 5}},
        %{"key" => "Press", "name" => %{"en" => "Press"}, "initial_values" => %{"trust" => 4}}
      ])
    )

    ok!(
      ByKey.upsert(scenario, "label", [
        %{"key" => "bold", "name" => %{"en" => "Bold"}, "color" => "error"}
      ])
    )

    ok!(
      ByKey.upsert(scenario, "beat", [
        %{"key" => "Flood", "title" => %{"en" => "The flood"}},
        %{"key" => "Law", "title" => %{"en" => "Emergency law"}, "kind" => "election"}
      ])
    )
  end

  describe "upsert" do
    test "creates a scenario's content by key", %{scenario: scenario} do
      build!(scenario)

      data =
        ok!(
          ByKey.upsert(scenario, "option", [
            %{
              "beat" => "Flood",
              "key" => "Sandbags",
              "group" => "Gov",
              "name" => %{"en" => "Sandbags"},
              "labels" => ["bold"],
              "effects" => [%{"value" => "trust", "delta" => 2}]
            },
            %{
              "beat" => "Law",
              "key" => "Yes",
              "name" => %{"en" => "Pass it"},
              "effects" => [%{"value" => "trust", "group" => "Press", "delta" => -1}]
            }
          ])
        )

      assert data.results == [
               %{key: "Sandbags", action: :created},
               %{key: "Yes", action: :created}
             ]

      doc = Document.build(scenario)

      assert [
               %{key: "trust", position: 1},
               %{key: "mood", steps: [%{position: 1}, %{position: 2}]}
             ] = doc.values

      assert [%{key: "Gov", initial_values: %{"trust" => 5.0}}, %{key: "Press"}] = doc.groups
      assert [flood, law] = doc.timeline

      assert [
               %{
                 key: "Sandbags",
                 group: "Gov",
                 labels: ["bold"],
                 effects: [%{value: "trust", delta: 2.0}]
               }
             ] = flood.options

      assert [%{key: "Yes", effects: [%{value: "trust", group: "Press", delta: -1.0}]}] =
               law.options
    end

    test "updates only the given fields; localized text merges per locale", %{scenario: scenario} do
      build!(scenario)

      ok!(ByKey.upsert(scenario, "group", [%{"key" => "Gov", "name" => %{"de" => "Regierung"}}]))

      assert %{
               name: %{"en" => "Government", "de" => "Regierung"},
               initial_values: %{"trust" => 5.0}
             } =
               hd(Document.build(scenario).groups)

      ok!(ByKey.upsert(scenario, "group", [%{"key" => "Gov", "name" => %{"de" => ""}}]))
      assert hd(Document.build(scenario).groups).name == %{"en" => "Government"}
    end

    test "renames with new_key, warning about formulas for values", %{scenario: scenario} do
      build!(scenario)

      data = ok!(ByKey.upsert(scenario, "value", [%{"key" => "trust", "new_key" => "faith"}]))
      assert data.results == [%{key: "faith", action: :updated}]
      assert [warning] = data.warnings
      assert warning =~ "update the formulas"

      assert {:error, message} =
               ByKey.upsert(scenario, "group", [%{"key" => "Nobody", "new_key" => "X"}])

      assert message =~ "no group with this key to rename"
    end

    test "is all or nothing and names the failing item", %{scenario: scenario} do
      assert {:error, message} =
               ByKey.upsert(scenario, "group", [
                 %{"key" => "A", "name" => %{"en" => "A"}},
                 %{"key" => "B"}
               ])

      assert message == ~s{item 2 ("B"): name is required for a new group}
      assert Authoring.list_groups(scenario) == []
    end

    test "refuses unknown fields and missing keys", %{scenario: scenario} do
      assert {:error, msg} = ByKey.upsert(scenario, "group", [%{"key" => "A", "titel" => "x"}])
      assert msg =~ "unknown field(s) titel"

      assert {:error, msg} = ByKey.upsert(scenario, "group", [%{"name" => %{"en" => "A"}}])
      assert msg =~ "key is required"
    end

    test "checks effects against the beat's kind and the value's scope", %{scenario: scenario} do
      build!(scenario)
      option = %{"beat" => "Flood", "key" => "X", "group" => "Gov", "name" => %{"en" => "X"}}

      assert {:error, msg} =
               ByKey.upsert(scenario, "option", [
                 Map.put(option, "effects", [
                   %{"value" => "trust", "group" => "Press", "delta" => 1}
                 ])
               ])

      assert msg =~ "event effects always hit the deciding group"

      assert {:error, msg} =
               ByKey.upsert(scenario, "option", [
                 Map.put(option, "effects", [%{"value" => "mood", "delta" => 1}])
               ])

      assert msg =~ "counted by hand"

      assert {:error, msg} =
               ByKey.upsert(scenario, "option", [
                 %{
                   "beat" => "Law",
                   "key" => "Y",
                   "name" => %{"en" => "Y"},
                   "effects" => [%{"value" => "trust", "delta" => 1}]
                 }
               ])

      assert msg =~ "need the target group"

      assert {:error, msg} = ByKey.upsert(scenario, "option", [%{option | "beat" => "Nope"}])
      assert msg =~ ~s(no beat "Nope")

      assert {:error, msg} = ByKey.upsert(scenario, "option", [%{option | "group" => "Nope"}])
      assert msg =~ ~s(no group "Nope")
    end

    test "replaces an option's effects and labels when given", %{scenario: scenario} do
      build!(scenario)

      base = %{
        "beat" => "Flood",
        "key" => "X",
        "group" => "Gov",
        "name" => %{"en" => "X"},
        "labels" => ["bold"],
        "effects" => [%{"value" => "trust", "delta" => 2}]
      }

      ok!(ByKey.upsert(scenario, "option", [base]))

      ok!(
        ByKey.upsert(scenario, "option", [
          %{"beat" => "Flood", "key" => "X", "effects" => [], "labels" => []}
        ])
      )

      [option] = hd(Document.build(scenario).timeline).options
      refute Map.has_key?(option, :effects)
      refute Map.has_key?(option, :labels)
    end

    test "a beat's kind can't change while it has options", %{scenario: scenario} do
      build!(scenario)

      ok!(
        ByKey.upsert(scenario, "option", [
          %{"beat" => "Flood", "key" => "X", "group" => "Gov", "name" => %{"en" => "X"}}
        ])
      )

      assert {:error, msg} =
               ByKey.upsert(scenario, "beat", [%{"key" => "Flood", "kind" => "sidequest"}])

      assert msg =~ "kind can't change"
    end

    test "conditions are validated against the value keys", %{scenario: scenario} do
      build!(scenario)

      assert {:error, msg} =
               ByKey.upsert(scenario, "ending", [
                 %{"key" => "End", "title" => %{"en" => "End"}, "condition" => "global(nope) > 1"}
               ])

      assert msg =~ "unknown value key"

      ok!(
        ByKey.upsert(scenario, "ending", [
          %{"key" => "End", "title" => %{"en" => "End"}, "condition" => "global(trust) > 6"}
        ])
      )
    end
  end

  describe "delete" do
    test "deletes by key; an option needs its beat", %{scenario: scenario} do
      build!(scenario)

      ok!(
        ByKey.upsert(scenario, "option", [
          %{"beat" => "Flood", "key" => "X", "group" => "Gov", "name" => %{"en" => "X"}}
        ])
      )

      assert ByKey.delete(scenario, "option", "X") ==
               {:error, "beat (the beat's key) is required"}

      assert ByKey.delete(scenario, "option", "X", "Flood") == {:ok, :deleted}
      assert ByKey.delete(scenario, "group", "Press") == {:ok, :deleted}
      assert ByKey.delete(scenario, "label", "bold") == {:ok, :deleted}
      assert ByKey.delete(scenario, "beat", "Law") == {:ok, :deleted}
      assert ByKey.delete(scenario, "page", "Nope") == {:error, ~s(no page "Nope")}
      assert ByKey.delete(scenario, "scenario", "x") == {:error, ~s(unknown type "scenario")}

      doc = Document.build(scenario)
      assert [%{key: "Gov"}] = doc.groups
      assert [%{key: "Flood"} = flood] = doc.timeline
      refute Map.has_key?(flood, :options)
    end
  end

  describe "update_scenario" do
    test "sets the scenario's fields, the Overall Index and its bands", %{scenario: scenario} do
      build!(scenario)

      assert {:ok, %{warnings: []}} =
               ByKey.update_scenario(scenario, %{
                 "tagline" => %{"en" => "When the river rises"},
                 "overall_index" => %{
                   "name" => %{"en" => "Cohesion"},
                   "formula" => "trust",
                   "min" => 0,
                   "max" => 10,
                   "bands" => [%{"en" => "Broken"}, %{"en" => "Holding"}]
                 }
               })

      doc = Document.build(Authoring.get_scenario!(scenario.id))
      assert doc.tagline == %{"en" => "When the river rises"}

      assert %{
               name: %{"en" => "Cohesion"},
               formula: "trust",
               min: +0.0,
               max: 10.0,
               bands: [%{position: 0, name: %{"en" => "Broken"}}, %{position: 1}]
             } = doc.overall_index
    end

    test "warns about unknown keys in the index formula", %{scenario: scenario} do
      assert {:ok, %{warnings: [warning]}} =
               ByKey.update_scenario(scenario, %{"overall_index" => %{"formula" => "trust + 1"}})

      assert warning =~ ~s("trust")
    end

    test "refuses visibility and unknown fields", %{scenario: scenario} do
      assert {:error, msg} = ByKey.update_scenario(scenario, %{"visibility" => "published"})
      assert msg =~ "unknown field(s) visibility"

      assert {:error, msg} =
               ByKey.update_scenario(scenario, %{"overall_index" => %{"colour" => 1}})

      assert msg =~ "overall_index.colour"
    end

    test "rolls back on an invalid field", %{scenario: scenario} do
      assert {:error, msg} =
               ByKey.update_scenario(scenario, %{
                 "tagline" => %{"en" => "x"},
                 "overall_index" => %{"min" => 10, "max" => 0}
               })

      assert msg =~ "overall_index_max"
      assert Authoring.get_scenario!(scenario.id).tagline == %{}
    end
  end
end
