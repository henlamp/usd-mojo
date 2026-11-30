// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
namespace {
bool supported_value_type(const TfType &base) {
#define USDM_VALUE_TYPE(T, Width, Member)                                                             \
    if (base == TfType::Find<T>())                                                     \
        return true;
#include "value_types.inc"
#undef USDM_VALUE_TYPE
    return false;
}
const UsdPrimDefinition &registered_definition(const char *name) {
    require(name && *name, "Schema name is required");
    const auto &registry = UsdSchemaRegistry::GetInstance();
    const TfToken token(name);
    const auto *definition = registry.FindConcretePrimDefinition(token);
    if (!definition) definition = registry.FindAppliedAPIPrimDefinition(token);
    if (!definition) definition = registry.FindAbstractPrimDefinition(token);
    require(definition, "Schema has no registered prim definition", ErrorKind::NotFound);
    return *definition;
}
} // namespace
USDM_API uint64_t usdm_value_types() noexcept {
    return protect_owned([] {
        auto result = std::make_unique<StringsOwner>();
        auto types = SdfSchema::GetInstance().GetAllTypes();
        std::sort(types.begin(), types.end(), [](const auto &a, const auto &b) {
            return a.GetAsToken().GetString() < b.GetAsToken().GetString();
        });
        for (const auto &type : types) {
            bool view = false;
            if (type.IsArray()) {
                NativeArrayOwner array;
                array.type = type.GetAsToken().GetString();
                array.value = type.GetDefaultValue();
                try {
                    describe_array(array);
                    view = true;
                } catch (const BridgeError &e) {
                    if (e.kind != ErrorKind::Unsupported)
                        throw;
                }
            }
            const auto base = type.GetScalarType().GetType();
            result->values.insert(
                result->values.end(),
                {type.GetAsToken().GetString(), base.GetTypeName(),
                 type.GetRole().GetString(), type.IsArray() ? "1" : "0",
                 supported_value_type(base) ? "1" : "0", view ? "1" : "0"});
        }
        return result;
    });
}
USDM_API uint64_t usdm_schema_types() noexcept {
    return protect_owned([] {
        auto result = std::make_unique<StringsOwner>();
        std::set<TfType> types;
        PlugRegistry::GetAllDerivedTypes(TfType::Find<UsdSchemaBase>(), &types);
        const auto &registry = UsdSchemaRegistry::GetInstance();
        std::map<std::string, std::pair<std::string, const UsdPrimDefinition *>>
            entries;
        for (const auto &type : types) {
            auto name = UsdSchemaRegistry::GetSchemaTypeName(type);
            if (name.IsEmpty())
                continue;
            const auto *definition = registry.FindConcretePrimDefinition(name);
            std::string kind = "typed";
            if (!definition) {
                definition = registry.FindAppliedAPIPrimDefinition(name);
                kind = "api";
            }
            if (!definition) {
                definition = registry.FindAbstractPrimDefinition(name);
                kind = "abstract";
            }
            if (!definition)
                kind = "unapplied";
            entries.emplace(name.GetString(), std::make_pair(kind, definition));
        }
        for (const auto &entry : entries) {
            std::string names;
            if (entry.second.second)
                for (const auto &name : entry.second.second->GetPropertyNames())
                    names += name.GetString() + "\n";
            result->values.insert(result->values.end(),
                                  {entry.first, entry.second.first, names});
        }
        return result;
    });
}
USDM_API uint64_t usdm_schema_property_info(const char *name) noexcept {
    return protect_owned([&] {
        const auto &definition = registered_definition(name);
        auto result = std::make_unique<StringsOwner>();
        for (const auto &property_name : definition.GetPropertyNames()) {
            auto property = definition.GetPropertyDefinition(property_name);
            require(bool(property), "Invalid SDK schema property", ErrorKind::Internal);
            auto attribute = definition.GetAttributeDefinition(property_name);
            SdfValueTypeName type;
            VtValue fallback;
            bool has_fallback = false, supported = false;
            if (attribute) {
                type = attribute.GetTypeName();
                has_fallback = attribute.GetFallbackValue(&fallback);
                supported = bool(type) && supported_value_type(type.GetScalarType().GetType());
            }
            std::string metadata;
            for (const auto &key : property.ListMetadataFields()) metadata += key.GetString() + "\n";
            result->values.insert(result->values.end(), {
                property_name.GetString(), attribute ? "attribute" : "relationship",
                type ? type.GetAsToken().GetString() : "",
                type ? type.GetRole().GetString() : "",
                property.GetVariability() == SdfVariabilityUniform ? "uniform" : "varying",
                has_fallback ? "1" : "0", supported ? "1" : "0",
                metadata});
        }
        return result;
    });
}
USDM_API uint64_t usdm_schema_fallback(const char *name, const char *property) noexcept {
    return protect_owned([&] {
        require(property && *property, "Property name is required");
        auto attribute = registered_definition(name).GetAttributeDefinition(TfToken(property));
        require(bool(attribute), "Schema attribute is not registered", ErrorKind::NotFound);
        VtValue value;
        require(attribute.GetFallbackValue(&value), "Schema attribute has no fallback", ErrorKind::NotFound);
        return domain_value(value, attribute.GetTypeNameToken().GetString());
    });
}
