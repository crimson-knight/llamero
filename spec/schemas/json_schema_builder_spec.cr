require "../spec_helper"

enum TestTicketStatus
  Open
  InProgress
end

@[Flags]
enum TestTicketLabels
  Bug
  Billing
end

class TestCollectionGrammar < Llamero::BaseGrammar
  property maybe_texts : Hash(String, String?) = {} of String => String?
  property mixed : Hash(String, Int32 | String) = {} of String => Int32 | String
  property anything : Hash(String, JSON::Any) = {} of String => JSON::Any
  property unique_names : Set(String) = Set(String).new
  property labels : TestTicketLabels = TestTicketLabels::None
  @[JSON::Field(key: "firstName")]
  property first_name : String = ""
  @[JSON::Field(ignore: true)]
  property cache : Hash(String, String) = {} of String => String
end

class TestHeaders < Hash(String, String)
end

class TestUnionGrammar < Llamero::BaseGrammar
  property answer : Int32 | String = ""
  property maybe_answer : Int32 | String | Nil = nil
  property sizes : Int32 | Int64 = 0
  property optional_names : Set(String?) = Set(String?).new
  property mixed_set : Set(Int32 | String) = Set(Int32 | String).new
  property lists : Hash(String, Array(Int32 | String)) = {} of String => Array(Int32 | String)
  property nothing : Hash(String, Nil) = {} of String => Nil
  property headers : TestHeaders = TestHeaders.new
end

class TestVehicleGrammar < Llamero::BaseGrammar
  property wheels : Int32 = 4
end

class TestTruckGrammar < TestVehicleGrammar
  property bed_length : Float64 = 0.0
end

class TestGarageGrammar < Llamero::BaseGrammar
  property main : TestVehicleGrammar? = nil
  property others : Array(TestVehicleGrammar) = [] of TestVehicleGrammar
  property truck : TestTruckGrammar = TestTruckGrammar.from_json("{}")
  property headers : Hash(String, String)? = nil
end

# Shares its name with an enum of llamero's own.
enum Provider
  Stripe
  Paypal
end

# Shares its name with a class of llamero's own.
class Message < Llamero::BaseGrammar
  property subject : String = ""
end

module TestShop
  class Item < Llamero::BaseGrammar
    property price : Int32 = 0
  end
end

module TestWarehouse
  class Item < Llamero::BaseGrammar
    property shelf : String = ""
  end
end

class TestSharedNamesGrammar < Llamero::BaseGrammar
  property provider : Provider = Provider::Stripe
  property maybe_provider : Provider? = nil
  property providers : Array(Provider) = [] of Provider
  property by_name : Hash(String, Provider) = {} of String => Provider
  property provider_or_id : Provider | Int32 = 0
  property providers_or_id : Array(Provider) | Int32 = 0
  property message : Message? = nil
  property shop_item : TestShop::Item? = nil
  property warehouse_item : TestWarehouse::Item? = nil
end

class TestTreeGrammar < Llamero::BaseGrammar
  property children : Array(TestTreeGrammar) = [] of TestTreeGrammar
  property by_name : Hash(String, TestTreeGrammar) = {} of String => TestTreeGrammar
end

class TestTicketGrammar < Llamero::BaseGrammar
  property status : TestTicketStatus = TestTicketStatus::Open
  property previous_status : TestTicketStatus? = nil
  property counts_by_label : Hash(String, Int32) = {} of String => Int32
  property notes : Hash(String, String)? = nil
end

describe Llamero::JsonSchemaBuilder do
  describe "#build" do
    it "generates schema for simple grammar with primitives" do
      schema = TestPersonGrammar.to_json_schema

      schema["type"]?.should eq(JSON::Any.new("object"))
      schema["additionalProperties"]?.should eq(JSON::Any.new(false))

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        props["name"]?.try(&.as_h).try(&.["type"]?).should eq(JSON::Any.new("string"))
        props["age"]?.try(&.as_h).try(&.["type"]?).should eq(JSON::Any.new("integer"))
      end
    end

    it "includes required properties" do
      schema = TestPersonGrammar.to_json_schema

      required = schema["required"]?.try(&.as_a.map(&.as_s))
      required.should_not be_nil

      if req = required
        req.should contain("name")
        req.should contain("age")
      end
    end

    it "generates schema with arrays" do
      schema = TestAnalysisGrammar.to_json_schema

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        tags_schema = props["tags"]?.try(&.as_h)
        tags_schema.should_not be_nil

        if ts = tags_schema
          ts["type"]?.should eq(JSON::Any.new("array"))
          items = ts["items"]?.try(&.as_h)
          items.try(&.["type"]?).should eq(JSON::Any.new("string"))
        end
      end
    end

    it "generates schema with float types" do
      schema = TestAnalysisGrammar.to_json_schema

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        score_schema = props["score"]?.try(&.as_h)
        score_schema.should_not be_nil

        if ss = score_schema
          ss["type"]?.should eq(JSON::Any.new("number"))
        end
      end
    end

    it "generates schema with nested objects" do
      schema = NestedGrammar.to_json_schema

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        person_schema = props["person"]?.try(&.as_h)
        person_schema.should_not be_nil
      end

      # Should have $defs for nested types
      defs = schema["$defs"]?.try(&.as_h)
      defs.should_not be_nil
    end

    it "lists enum members the way Crystal writes them to JSON" do
      properties = TestTicketGrammar.to_json_schema["properties"]

      properties["status"].to_json.should eq(%({"type":"string","enum":["open","in_progress"]}))
      properties["previous_status"].to_json.should eq(%({"type":["string","null"],"enum":["open","in_progress",null]}))
      TestTicketStatus::InProgress.to_json.should eq(%("in_progress"))
    end

    it "describes a Hash as an object with free-form keys" do
      properties = TestTicketGrammar.to_json_schema["properties"]

      properties["counts_by_label"].to_json.should eq(%({"type":"object","additionalProperties":{"type":"integer"}}))
      properties["notes"].to_json.should eq(%({"anyOf":[{"type":"object","additionalProperties":{"type":"string"}},{"type":"null"}]}))
    end

    it "describes nilable, mixed and free Hash values, sets and flags" do
      properties = TestCollectionGrammar.to_json_schema["properties"]

      properties["maybe_texts"]["additionalProperties"].to_json.should eq(%({"type":["string","null"]}))
      properties["mixed"]["additionalProperties"].to_json.should eq(%({"anyOf":[{"type":"integer"},{"type":"string"}]}))
      properties["anything"]["additionalProperties"].to_json.should eq("{}")
      properties["unique_names"].to_json.should eq(%({"type":"array","items":{"type":"string"}}))
      properties["labels"].to_json.should eq(%({"type":"array","items":{"type":"string","enum":["bug","billing"]}}))
      TestTicketLabels.from_json(%(["bug","billing"])).should eq(TestTicketLabels::All)
    end

    it "describes every member of a union, wherever it appears" do
      schema = TestUnionGrammar.to_json_schema
      properties = schema["properties"]
      either = %({"anyOf":[{"type":"integer"},{"type":"string"}]})

      properties["answer"].to_json.should eq(either)
      properties["maybe_answer"].to_json.should eq(%({"anyOf":[{"type":"integer"},{"type":"string"},{"type":"null"}]}))
      schema["required"].as_a.should_not contain("maybe_answer")
      properties["sizes"].to_json.should eq(%({"type":"integer"}))
      properties["optional_names"]["items"].to_json.should eq(%({"type":["string","null"]}))
      properties["mixed_set"]["items"].to_json.should eq(either)
      properties["lists"]["additionalProperties"]["items"].to_json.should eq(either)
      properties["nothing"]["additionalProperties"].to_json.should eq(%({"type":"null"}))
      properties["headers"].to_json.should eq(%({"type":"object","additionalProperties":{"type":"string"}}))
    end

    it "describes types that other classes inherit from" do
      schema = TestGarageGrammar.to_json_schema
      vehicle = %({"$ref":"#/$defs/TestVehicleGrammar"})

      schema["properties"]["main"]["anyOf"][0].to_json.should eq(vehicle)
      schema["properties"]["others"]["items"].to_json.should eq(vehicle)
      schema["$defs"].as_h.keys.sort.should eq(["TestTruckGrammar", "TestVehicleGrammar"])
      schema["$defs"]["TestVehicleGrammar"]["properties"].as_h.keys.should eq(["wheels"])
      schema["$defs"]["TestTruckGrammar"]["properties"].as_h.keys.should eq(["wheels", "bed_length"])
    end

    it "keeps an app's types apart from llamero's and from each other" do
      schema = TestSharedNamesGrammar.to_json_schema
      properties = schema["properties"]
      provider = %({"type":"string","enum":["stripe","paypal"]})

      properties["provider"].to_json.should eq(provider)
      properties["maybe_provider"]["enum"].to_json.should eq(%(["stripe","paypal",null]))
      properties["providers"]["items"].to_json.should eq(provider)
      properties["by_name"]["additionalProperties"].to_json.should eq(provider)
      properties["provider_or_id"]["anyOf"].as_a.map(&.to_json).should contain(provider)
      properties["providers_or_id"]["anyOf"].as_a.map(&.to_json).should contain(%({"type":"array","items":#{provider}}))
      schema["$defs"]["Message"]["properties"].as_h.keys.should eq(["subject"])
      schema["$defs"]["TestShop_Item"]["properties"].as_h.keys.should eq(["price"])
      schema["$defs"]["TestWarehouse_Item"]["properties"].as_h.keys.should eq(["shelf"])
    end

    it "describes a type that holds itself" do
      schema = JSON.parse(TestTreeGrammar.to_json_schema_string)
      node = %({"$ref":"#/$defs/TestTreeGrammar"})

      schema["properties"]["children"]["items"].to_json.should eq(node)
      schema["$defs"]["TestTreeGrammar"]["properties"]["by_name"]["additionalProperties"].to_json.should eq(node)
    end

    it "uses each field's JSON name and leaves out ignored fields" do
      schema = TestCollectionGrammar.to_json_schema

      schema["properties"].as_h.has_key?("firstName").should be_true
      schema["properties"].as_h.has_key?("first_name").should be_false
      schema["properties"].as_h.has_key?("cache").should be_false
      schema["required"].as_a.should contain("firstName")
    end

    it "includes schema version" do
      schema = TestPersonGrammar.to_json_schema
      schema_val = schema["$schema"]?.try(&.as_s)
      schema_val.should_not be_nil
      schema_val.not_nil!.should contain("json-schema.org")
    end
  end

  describe "#to_json_schema_string" do
    it "returns valid JSON string" do
      json_str = TestPersonGrammar.to_json_schema_string

      # Should be valid JSON
      parsed = JSON.parse(json_str)
      parsed["type"]?.should eq(JSON::Any.new("object"))
    end
  end
end
