// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
// One attribute of many prims as packed components, and its reverse.
#include <pxr/usd/usd/resolveInfo.h>

namespace {
// Packed host components of one USD scalar type; quaternions are ordered WXYZ.
template <class T> struct Packed {
    static constexpr bool numeric = Wire<T>::native_view;
    static constexpr size_t width = Wire<T>::width;
    using Component = typename std::conditional_t<numeric, Wire<T>, Wire<uint8_t>>::Component;
    static void put(const T &value, Component *out) {
        if constexpr (numeric)
            std::memcpy(static_cast<void *>(out), &value, sizeof(T));
    }
    static T get(const Component *in) {
        T value{};
        if constexpr (numeric)
            std::memcpy(static_cast<void *>(&value), in, sizeof(T));
        return value;
    }
};
template <class Q> struct PackedQuaternion {
    static constexpr bool numeric = true;
    static constexpr size_t width = 4;
    using Component = typename Q::ScalarType;
    static void put(const Q &value, Component *out) {
        out[0] = value.GetReal();
        for (int i = 0; i < 3; ++i)
            out[1 + i] = value.GetImaginary()[i];
    }
    static Q get(const Component *in) {
        return Q(in[0], typename Q::ImaginaryType(in[1], in[2], in[3]));
    }
};
template <> struct Packed<GfQuath> : PackedQuaternion<GfQuath> {};
template <> struct Packed<GfQuatf> : PackedQuaternion<GfQuatf> {};
template <> struct Packed<GfQuatd> : PackedQuaternion<GfQuatd> {};
template <> struct Packed<SdfTimeCode> {
    static constexpr bool numeric = true;
    static constexpr size_t width = 1;
    using Component = double;
    static void put(const SdfTimeCode &value, double *out) { *out = value.GetValue(); }
    static SdfTimeCode get(const double *in) { return SdfTimeCode(*in); }
};

struct ColumnOwner {
    std::string type;
    uint64_t kind = 0, width = 1, component_size = 0;
    std::vector<uint8_t> data;
    std::vector<int32_t> states;
    std::vector<int64_t> offsets{0};
    std::vector<std::string> texts;
};
ColumnOwner &column_owner(uint64_t h) {
    require(h, "Attribute column is closed");
    return *reinterpret_cast<ColumnOwner *>(h);
}
enum ColumnState : int32_t { Missing = 0, Fallback = 1, Authored = 2 };

template <class T> void append_component(ColumnOwner &o, const T &value) {
    using P = Packed<T>;
    if constexpr (P::numeric) {
        const auto size = P::width * sizeof(typename P::Component);
        const auto start = o.data.size();
        o.data.resize(start + size);
        typename P::Component components[P::width];
        P::put(value, components);
        std::memcpy(o.data.data() + start, components, size);
    } else {
        ValueOwner text;
        Wire<T>::put(text, value);
        o.texts.push_back(std::move(text.texts.at(0)));
    }
}
// A row without a value keeps its place: NaN for real numbers, otherwise zero.
template <class T> void append_missing(ColumnOwner &o) {
    using P = Packed<T>;
    if constexpr (P::numeric) {
        using C = typename P::Component;
        C components[P::width];
        for (auto &c : components) {
            if constexpr (std::is_same_v<C, GfHalf>)
                c = GfHalf::qNan();
            else if constexpr (std::is_floating_point_v<C>)
                c = std::numeric_limits<C>::quiet_NaN();
            else
                c = 0;
        }
        const auto start = o.data.size();
        o.data.resize(start + sizeof(components));
        std::memcpy(o.data.data() + start, components, sizeof(components));
    } else {
        o.texts.emplace_back();
    }
}
int32_t column_state(const UsdAttribute &a, UsdTimeCode time) {
    switch (a.GetResolveInfo(time).GetSource()) {
    case UsdResolveInfoSourceNone:
        return Missing;
    case UsdResolveInfoSourceFallback:
        return Fallback;
    default:
        return Authored;
    }
}
template <class T>
bool fill_column(ColumnOwner &o, const VtValue &sample, bool array,
                 const std::vector<UsdAttribute> &attributes, UsdTimeCode time) {
    if (!(array ? sample.IsHolding<VtArray<T>>() : sample.IsHolding<T>()))
        return false;
    using P = Packed<T>;
    if constexpr (P::numeric) {
        o.kind = component_kind<typename P::Component>();
        o.width = P::width;
        o.component_size = sizeof(typename P::Component);
    }
    int64_t elements = 0;
    for (const auto &a : attributes) {
        int32_t state = a ? column_state(a, time) : int32_t(Missing);
        VtValue value;
        if (state != Missing && !a.Get(&value, time))
            state = Missing;
        if (array) {
            if (state != Missing) {
                require(value.IsHolding<VtArray<T>>(),
                        "Attribute <" + a.GetPath().GetString() + "> does not hold " + o.type,
                        ErrorKind::TypeMismatch);
                for (const auto &item : value.UncheckedGet<VtArray<T>>()) {
                    append_component(o, item);
                    ++elements;
                }
            }
        } else {
            if (state == Missing)
                append_missing<T>(o);
            else {
                require(value.IsHolding<T>(),
                        "Attribute <" + a.GetPath().GetString() + "> does not hold " + o.type,
                        ErrorKind::TypeMismatch);
                append_component(o, value.UncheckedGet<T>());
            }
            ++elements;
        }
        o.states.push_back(state);
        o.offsets.push_back(elements);
    }
    return true;
}
void fill_column(ColumnOwner &o, const VtValue &sample, bool array,
                 const std::vector<UsdAttribute> &attributes, UsdTimeCode time) {
#define USDM_VALUE_TYPE(T, Width, Member)                                                          \
    if (fill_column<T>(o, sample, array, attributes, time))                                        \
        return;
#include "value_types.inc"
#undef USDM_VALUE_TYPE
    throw BridgeError(ErrorKind::Unsupported, "No attribute column for USD type " + o.type);
}
SdfValueTypeName column_type(const char *name) {
    require(name && *name, "Attribute column requires a USD type name");
    auto type = SdfSchema::GetInstance().FindType(TfToken(name));
    require(bool(type), std::string("Unknown USD attribute type: ") + name,
            ErrorKind::Unsupported);
    return type;
}
} // namespace

USDM_API uint64_t usdm_column_open(uint64_t h, uint64_t paths, const char *name, const char *type,
                                   double t, int32_t d) noexcept {
    return protect_owned([&] {
        const auto time = time_code(t, d);
        const auto key = attr_name(name);
        const auto &rows = strings_owner(paths).values;
        auto result = std::make_unique<ColumnOwner>();
        require(type && *type, "Attribute column requires a USD type name");
        result->type = type;
        const bool relationship = result->type == "rel";
        const auto expected = relationship ? SdfValueTypeName() : column_type(type);
        std::vector<UsdAttribute> attributes;
        for (const auto &path : rows) {
            const auto p = prim(h, path.c_str());
            const auto property = p.GetProperty(key);
            const auto where = "<" + path + "." + key.GetString() + "> ";
            if (relationship) {
                require(!property || property.Is<UsdRelationship>(), where + "is an attribute",
                        ErrorKind::TypeMismatch);
                SdfPathVector targets;
                if (property)
                    p.GetRelationship(key).GetForwardedTargets(&targets);
                for (const auto &target : targets)
                    result->texts.push_back(target.GetString());
                const bool authored = property && property.IsAuthored();
                result->states.push_back(authored ? Authored : Missing);
                result->offsets.push_back(int64_t(result->texts.size()));
                continue;
            }
            require(!property || property.Is<UsdAttribute>(), where + "is a relationship",
                    ErrorKind::TypeMismatch);
            attributes.push_back(p.GetAttribute(key));
            if (attributes.back())
                require(attributes.back().GetTypeName() == expected,
                        where + "has type " +
                            attributes.back().GetTypeName().GetAsToken().GetString() + ", not " +
                            result->type,
                        ErrorKind::TypeMismatch);
        }
        if (!relationship)
            fill_column(*result, expected.GetDefaultValue(), expected.IsArray(), attributes, time);
        return result;
    });
}
USDM_API void usdm_column_close(uint64_t h) noexcept { delete reinterpret_cast<ColumnOwner *>(h); }
USDM_API int32_t usdm_column_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            auto &o = column_owner(h);
            require(out && size == 8, "Invalid column metadata extent");
            batch_buffer(out, o.states);
            batch_buffer(out + 2, o.offsets);
            out[4] = reinterpret_cast<uintptr_t>(o.data.data());
            out[5] = o.component_size ? o.data.size() / o.component_size : 0;
            out[6] = o.kind;
            out[7] = o.width;
            return int32_t(0);
        },
        int32_t(-1));
}
USDM_API uint64_t usdm_column_texts(uint64_t h) noexcept {
    return protect_owned([&] {
        auto &o = column_owner(h);
        require(!o.kind, "Numeric attribute columns have no texts", ErrorKind::TypeMismatch);
        auto result = std::make_unique<StringsOwner>();
        result->values = o.texts;
        return result;
    });
}
USDM_API uint64_t usdm_find_prims(uint64_t h, const char *root, const char *type,
                                  const char *schema, const char *property,
                                  int32_t proxies) noexcept {
    return protect_owned([&] {
        require(root && type && schema && property, "Null prim query");
        require(*type || *schema || *property, "Prim query requires a criterion");
        auto stage = owner(h).stage;
        SdfPath path(root);
        require(path.IsAbsoluteRootOrPrimPath(), "Invalid prim query root");
        auto start = stage->GetPrimAtPath(path);
        require(bool(start), std::string("Prim does not exist: ") + root, ErrorKind::NotFound);
        const TfToken type_token(type), schema_token(schema), property_token(property);
        const auto known = *type ? UsdSchemaRegistry::GetTypeFromName(type_token) : TfType();
        const std::string instances = std::string(schema) + ":";
        const bool space = *property && std::string(property).back() == ':';
        auto matches = [&](const UsdPrim &p) {
            // Vendor types are unknown to the SDK and only comparable by name.
            if (*type && p.GetTypeName() != type_token && !(known && p.IsA(known)))
                return false;
            if (*schema) {
                const auto applied = applied_schemas(p);
                if (std::none_of(applied.begin(), applied.end(), [&](const TfToken &name) {
                        return name == schema_token || name.GetString().rfind(instances, 0) == 0;
                    }))
                    return false;
            }
            if (!*property)
                return true;
            if (!space)
                return p.HasProperty(property_token) && p.GetProperty(property_token).IsAuthored();
            return !p.GetAuthoredPropertiesInNamespace(property).empty();
        };
        auto result = std::make_unique<StringsOwner>();
        Usd_PrimFlagsPredicate predicate = UsdPrimDefaultPredicate;
        if (proxies)
            predicate = UsdTraverseInstanceProxies();
        // The SDK range would enter an instance if it starts inside of one.
        if (start.IsInstanceProxy() && !proxies)
            return result;
        for (const auto &p : UsdPrimRange(start, predicate))
            if (!p.IsPseudoRoot() && matches(p))
                result->values.push_back(p.GetPath().GetString());
        return result;
    });
}
USDM_API uint64_t usdm_property_union(uint64_t h, uint64_t paths, const char *space) noexcept {
    return protect_owned([&] {
        require(space != nullptr, "Null property namespace");
        std::set<std::string> names;
        for (const auto &path : strings_owner(paths).values) {
            const auto p = prim(h, path.c_str());
            for (const auto &property : *space ? p.GetAuthoredPropertiesInNamespace(space)
                                               : p.GetAuthoredProperties())
                names.insert(property.GetName().GetString());
        }
        auto result = std::make_unique<StringsOwner>();
        result->values.assign(names.begin(), names.end());
        return result;
    });
}
