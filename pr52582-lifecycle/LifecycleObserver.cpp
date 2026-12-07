#include <Windows.h>
#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Management.Deployment.h>
#include <modules/interface/powertoy_module_interface.h>

#include <algorithm>
#include <array>
#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace
{
    struct ModuleSpec
    {
        std::wstring_view selector;
        std::wstring_view dll;
        std::wstring_view packageName;
        bool hasExtendedOnly;
    };

    constexpr std::array modules{
        ModuleSpec{ L"PowerRename", L"PowerToys.PowerRenameExt.dll", L"Microsoft.PowerToys.PowerRenameContextMenu", true },
        ModuleSpec{ L"FileLocksmith", L"PowerToys.FileLocksmithExt.dll", L"Microsoft.PowerToys.FileLocksmithContextMenu", true },
        ModuleSpec{ L"ImageResizer", L"PowerToys.ImageResizerExt.dll", L"Microsoft.PowerToys.ImageResizerContextMenu", false },
        ModuleSpec{ L"NewPlus", L"PowerToys.NewPlus.ShellExtension.dll", L"Microsoft.PowerToys.NewPlusContextMenu", false },
    };

    std::wstring EnvironmentValue(const wchar_t* name)
    {
        const DWORD required = GetEnvironmentVariableW(name, nullptr, 0);
        if (required == 0)
        {
            return {};
        }
        std::vector<wchar_t> buffer(required);
        const DWORD copied = GetEnvironmentVariableW(name, buffer.data(), required);
        if (copied == 0 || copied >= required)
        {
            throw std::runtime_error("Environment qualification changed");
        }
        return { buffer.data(), copied };
    }

    struct LoadedModule
    {
        HMODULE library = nullptr;
        powertoy_create_func create = nullptr;
        PowertoyModuleIface* instance = nullptr;

        explicit LoadedModule(const std::filesystem::path& path)
        {
            library = LoadLibraryExW(
                path.c_str(), nullptr,
                LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
            if (!library)
            {
                throw std::runtime_error("Original payload DLL or dependency could not load");
            }
            create = reinterpret_cast<powertoy_create_func>(GetProcAddress(library, "powertoy_create"));
            if (!create)
            {
                FreeLibrary(library);
                library = nullptr;
                throw std::runtime_error("Original module factory is absent");
            }
        }

        LoadedModule(const LoadedModule&) = delete;
        LoadedModule& operator=(const LoadedModule&) = delete;

        ~LoadedModule()
        {
            if (instance)
            {
                try
                {
                    instance->disable();
                    instance->destroy();
                }
                catch (...)
                {
                    // The isolated job is discarded; cleanup failure cannot turn a case into PASS.
                }
            }
            if (library)
            {
                FreeLibrary(library);
            }
        }

        void Create()
        {
            if (instance)
            {
                throw std::runtime_error("Module instance already exists");
            }
            instance = create();
            if (!instance)
            {
                throw std::runtime_error("Original module factory returned null");
            }
        }

        void DestroyWithoutDisable()
        {
            auto* current = instance;
            instance = nullptr;
            current->destroy();
        }

        void Unload()
        {
            if (instance || !library)
            {
                throw std::runtime_error("Unload requires a destroyed original module");
            }
            if (!FreeLibrary(library))
            {
                throw std::runtime_error("Original module DLL did not unload");
            }
            library = nullptr;
            create = nullptr;
        }
    };

    std::vector<std::wstring> RegisteredPackages(std::wstring_view name)
    {
        winrt::Windows::Management::Deployment::PackageManager manager;
        std::vector<std::wstring> result;
        for (const auto& package : manager.FindPackagesForUser(L""))
        {
            if (std::wstring_view{ package.Id().Name() } == name)
            {
                result.emplace_back(package.Id().FullName());
            }
        }
        return result;
    }

    std::string PackageNamesJson(const std::vector<std::wstring>& packages)
    {
        using namespace winrt::Windows::Data::Json;
        JsonArray names;
        for (const auto& package : packages)
        {
            names.Append(JsonValue::CreateStringValue(package));
        }
        return winrt::to_string(names.Stringify());
    }

    void RequirePresence(std::wstring_view packageName, bool expected, const char* caseName)
    {
        const auto packages = RegisteredPackages(packageName);
        const bool passed = expected ? packages.size() == 1 : packages.empty();
        std::cout << "{\"case\":\"" << caseName << "\",\"passed\":"
                  << (passed ? "true" : "false") << ",\"registered_count\":"
                  << packages.size() << ",\"package_full_names\":"
                  << PackageNamesJson(packages) << "}\n";
        if (!passed)
        {
            throw std::runtime_error("Observed production lifecycle state did not match expectation");
        }
    }

    void SetExtendedOnly(PowertoyModuleIface* module, bool enabled)
    {
        using namespace winrt::Windows::Data::Json;
        JsonObject properties;
        const auto addBool = [&](const wchar_t* key, bool value) {
            JsonObject setting;
            setting.SetNamedValue(L"value", JsonValue::CreateBooleanValue(value));
            properties.SetNamedValue(key, setting);
        };
        addBool(L"bool_show_extended_menu", enabled);
        addBool(L"bool_persist_input", false);
        addBool(L"bool_mru_enabled", false);
        addBool(L"bool_show_icon_on_menu", true);
        addBool(L"bool_use_boost_lib", false);
        JsonObject count;
        count.SetNamedValue(L"value", JsonValue::CreateNumberValue(10));
        properties.SetNamedValue(L"int_max_mru_size", count);
        JsonObject config;
        config.SetNamedValue(L"name", JsonValue::CreateStringValue(module->get_key()));
        config.SetNamedValue(L"properties", properties);
        module->set_config(config.Stringify().c_str());
    }

    void Exercise(const ModuleSpec& spec, const std::filesystem::path& payload)
    {
        if (!RegisteredPackages(spec.packageName).empty())
        {
            throw std::runtime_error("Isolated baseline is not empty; refusing to touch existing registration");
        }
        LoadedModule module{ payload / spec.dll };
        module.Create();
        if (spec.hasExtendedOnly)
        {
            SetExtendedOnly(module.instance, false);
        }

        module.instance->enable();
        RequirePresence(spec.packageName, true, "enable_registers_original_package");
        module.instance->disable();
        RequirePresence(spec.packageName, false, "explicit_disable_unregisters");

        module.instance->enable();
        RequirePresence(spec.packageName, true, "reenable_registers");
        module.instance->disable();
        RequirePresence(spec.packageName, false, "second_disable_has_no_stale_cache");
        module.instance->enable();
        RequirePresence(spec.packageName, true, "third_enable_registers");

        if (spec.hasExtendedOnly)
        {
            SetExtendedOnly(module.instance, true);
            RequirePresence(spec.packageName, false, "extended_only_unregisters");
            SetExtendedOnly(module.instance, false);
            RequirePresence(spec.packageName, true, "leaving_extended_only_registers");
            SetExtendedOnly(module.instance, true);
            module.instance->disable();
            RequirePresence(spec.packageName, false, "extended_only_disabled_stays_unregistered");
            if (spec.selector == L"FileLocksmith")
            {
                // set_config refreshes FileLocksmith's enabled state from general settings.
                // Its default-enabled baseline therefore only represents enabled configuration changes.
                module.instance->enable();
                RequirePresence(spec.packageName, false, "reenabled_extended_only_stays_unregistered");
                SetExtendedOnly(module.instance, false);
                RequirePresence(spec.packageName, true, "leaving_extended_only_reenabled_registers");
            }
            else
            {
                SetExtendedOnly(module.instance, false);
                RequirePresence(spec.packageName, false, "disabled_config_does_not_register");
                module.instance->enable();
                RequirePresence(spec.packageName, true, "reenable_after_extended_only_registers");
            }
        }

        const auto beforeDestroy = RegisteredPackages(spec.packageName);
        module.DestroyWithoutDisable();
        const auto afterDestroy = RegisteredPackages(spec.packageName);
        const bool preserved = beforeDestroy == afterDestroy && afterDestroy.size() == 1;
        std::cout << "{\"case\":\"destroy_preserves_exact_package_full_name\",\"passed\":"
                  << (preserved ? "true" : "false") << ",\"before_full_names\":"
                  << PackageNamesJson(beforeDestroy) << ",\"after_full_names\":"
                  << PackageNamesJson(afterDestroy) << "}\n";
        if (!preserved)
        {
            throw std::runtime_error("Original destroy changed the registered package");
        }

        module.Unload();
        const auto afterUnload = RegisteredPackages(spec.packageName);
        const bool unloadPreserved = afterUnload == beforeDestroy && afterUnload.size() == 1;
        std::cout << "{\"case\":\"enabled_final_unload_preserves_exact_package_full_name\",\"passed\":"
                  << (unloadPreserved ? "true" : "false") << ",\"before_full_names\":"
                  << PackageNamesJson(beforeDestroy) << ",\"after_full_names\":"
                  << PackageNamesJson(afterUnload) << "}\n";
        if (!unloadPreserved)
        {
            throw std::runtime_error("Final original module DLL unload changed the registered package");
        }

        LoadedModule cleanup{ payload / spec.dll };
        cleanup.Create();
        cleanup.instance->disable();
        RequirePresence(spec.packageName, false, "isolated_cleanup_via_original_disable");
        cleanup.DestroyWithoutDisable();
        RequirePresence(spec.packageName, false, "disabled_destroy_does_not_register");
        cleanup.Unload();
        RequirePresence(spec.packageName, false, "disabled_final_unload_does_not_register");
    }
}

int wmain(int argc, wchar_t** argv)
{
    try
    {
        // Qualification is mandatory and checked before loading any production DLL.
        if (argc != 5 || std::wstring_view{ argv[1] } != L"--isolated-hosted"
            || EnvironmentValue(L"GITHUB_ACTIONS") != L"true"
            || EnvironmentValue(L"RUNNER_ENVIRONMENT") != L"github-hosted"
            || EnvironmentValue(L"RUNNER_OS") != L"Windows"
            || EnvironmentValue(L"PR52582_HEADLESS_ISOLATED_LEASE_ID").empty()
            || EnvironmentValue(L"PR52582_HEADLESS_ISOLATED_LEASE_ID") != argv[4])
        {
            std::cerr << "{\"qualification\":\"BLOCKED\",\"reason\":\"isolated hosted lease is required\"}\n";
            return 2;
        }
        const auto selected = std::find_if(modules.begin(), modules.end(), [&](const auto& spec) {
            return spec.selector == argv[2];
        });
        if (selected == modules.end() || !std::filesystem::path{ argv[3] }.is_absolute())
        {
            throw std::runtime_error("Unknown module or nonabsolute immutable payload path");
        }
        using GetVersion = LONG(WINAPI*)(OSVERSIONINFOW*);
        const auto getVersion = reinterpret_cast<GetVersion>(
            GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
        OSVERSIONINFOW version{};
        version.dwOSVersionInfoSize = static_cast<DWORD>(sizeof(version));
        if (!getVersion || getVersion(&version) != 0 || version.dwMajorVersion < 10
            || version.dwBuildNumber < 22000)
        {
            std::cerr << "{\"qualification\":\"BLOCKED\",\"reason\":\"Win11 package path is unavailable\"}\n";
            return 2;
        }
        winrt::init_apartment(winrt::apartment_type::multi_threaded);
        Exercise(*selected, argv[3]);
        winrt::uninit_apartment();
        std::cout << "{\"result\":\"PASS\",\"production_source_modified\":false}\n";
        return 0;
    }
    catch (const winrt::hresult_error& error)
    {
        std::cerr << "{\"result\":\"REQUIRES_ADJUDICATION\",\"winrt_hresult\":"
                  << error.code().value << "}\n";
        return 1;
    }
    catch (const std::exception& error)
    {
        std::cerr << "{\"result\":\"REQUIRES_ADJUDICATION\",\"reason\":\"" << error.what() << "\"}\n";
        return 1;
    }
}
