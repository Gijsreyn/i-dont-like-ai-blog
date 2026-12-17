---
title: "A first look at OCI registry discovery in Microsoft DSC"
status: draft            # published puts the post on the site
tags: ["Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "Microsoft DSC v3.4.0-preview.5 can list resources published in OCI registries like Azure Container Registry. A first look at discovery, the Registry resource and the new default registry, from the release and a build of main. Installing them is on main too, and gets its own post."       # shown in lists instead of the first words of the post
# feature_image: images/cover.png
# featured: true
feature_image: images/cover.jpg
---

If you want to know what DSC resources are available, Microsoft DSC has historically had just one honest answer: those which are installed (present) on the system. The [PowerShell Gallery][01] capability to get modules from the internet was implemented via PowerShell DSC. There is no gallery of Microsoft DSC v3 resources, and hence before this change there was no way to ask about other sources.

The first part of that is now altered by a combined pull request. With the addition of OCI registry discovery and `RegistryList` resource in [PR #1828][02] it is now possible for `dsc` to discover resources in OCI container registries (like Azure Container Registry) that are available but not installed. This is the same OCI mechanism that is used by Bicep extensions as described in my blog post [how to publish private Bicep extensions to OCI registries][03].

There are two things to note before we go further. Discovery was released as a pre-release version ([v3.4.0-preview.5 of 2026-12-08][04]) and not in the latest stable version ([v3.3.0 of 2026-09-17][05]). Also, it wasn't just that. In the eight days since that release, four additional pull requests have been merged into `main`. The resource has been renamed and gained an additional parameter; DSC has gained a default registry, and the second half of the story (installing what you discovered) has also been merged. All of these changes are not yet released. I have built `main` as it was on 17 December 2026 (commit `e20fc733` which refers to itself as `3.4.0-preview.6`) to test it out so anything beyond preview.5 may still be subject to change.

Install will be covered in a separate post. This article will cover discovery:

- What was released in v3.4.0-preview.5 and what has been merged into `main` since then.
- How to configure DSC to use a registry using the `Registry` resource.
- Default registry and why it didn't give me any results.
- What `dsc resource list` returns when a registry is configured.
- Authentication for private registries without a token file.
- Install which will be covered in the next post.

## The gallery DSC never had

Microsoft DSC is a command-line tool that runs resources and then exits. For dsc to run resources, they have to be present on your machine, so the way to find resources is to find modules or manifests manually - there is no "Index" to search.

PR #1828 is about the finding part of the answer. It is not about adding a Gallery as a single host service but about telling `dsc` how to find from the OCI registries you have configured - this is what the packaging RFC is aiming at.

The proposed solution ([RFC #1826][06]) mentions platform-specific resource packages, common implementation zip files, user-specific `resourceCache` of installed versions, and a PowerShell module called `DSCOras` for publish, discover, and acquire, which it calls a "proof-of-concept" and says is not meant to be released.

## What shipped in v3.4.0-preview.5

This PR introduces two new components that will be part of DSC installation on all platforms ([PR #1828][02]):

- Microsoft.Registry.OpenContainerInitiative/Discover (Discover extension) 0.1.0
- Microsoft.Registry.OpenContainerInitiative/RegistryList (resource) 0.1.0

In this PR there is also introduced a *network* Discover extension. A new [`discover.network` boolean][07] field was added to the extension manifest schema (defaulting to `false`). For resource search DSC will do local manifest searches, non-network Discover extensions and installed adapters. If these searches leave some queries still unresolved (i.e. queries that were not resolved because of missing version or required adapter) then it will reach out to network Discover extensions. Although a `dsc resource list` shows network extensions at the end of the list after local discovery they are still shown.

![Figure 1: How DSC looks up a resource once a network Discover extension is installed][21]

This is on top of plumbing in another related PR. [PR #1827][08] introduces a JSON-RPC `secret.get` function which does the opposite. The Discover extension can ask for a secret by name and vault before it is called via this method. This is used by the OCI extension to get the registry token during discovery.

![Figure 2: A registry token through the reverse secret.get request][22]

The [release notes for v3.4.0-preview.5][04] reference both #1828 and RFC #1826. It is a prerelease and was incorporated into `main` on December 5th, 2026.

## What was merged after the preview

Preview.5 is available now. `main` is four pull requests ahead:

| Pull request | Merged     | What it changes                                                                                                                              |
| ------------ | ---------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| [#1854][09]  | 2026-12-08 | `registries` is changed to be a map using the friendly name as key. Versions updated to 0.2.0                                                |
| [#1860][10]  | 2026-12-11 | Resource `RegistryList` changed to `Registry`                                                                                                |
| [#1861][11]  | 2026-12-15 | Add support for installing extensions including OCI `Installer` extension and per user resource cache. This will be covered in another post. |
| [#1872][12]  | 2026-12-16 | Added a builtin registry named `Microsoft`                                                                                                   |

First two are breaking changes if you were using preview.5. Configuration file schema type is now `Microsoft.Registry.OpenContainerInitiative/Registry`. Array based registries are not allowed anymore:

```text
ERROR Schema: [{"name":"x","location":"registry.example.com"}] is not of types "null", "object"
```

Last one affects startup process and will have special section later.

From this point all information is from this version. To ensure that each resource in the list is coming from a registry I separated `dsc` and registry related parts into separate folder without any other resources.

## Point DSC at a registry with the Registry resource

The list of registries to look into is controlled by the `Registry` resource. That creates a configuration file for different scopes ([Registry reference][13]):

- `currentUser` (default): `%LOCALAPPDATA%\dsc` on Windows and `~/.dsc` otherwise.
- `allUsers` (requires admin rights): `%ProgramData%\dsc` on Windows, `/Library/Application Support/dsc` on macOS and `/etc/dsc` on Linux.

And finally, a machine policy file. If multiple entries have the same friendly name, they will be resolved in order of all-users policy, current-user preference, and all-users preference. Policy-defined names cannot be overwritten. That gives enterprises the possibility to fix the target of a given name so users cannot modify it.

An example of configuring a registry for the current user is below. Each item has as its key the friendly name and requires only the `location` property:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
resources:
  - name: My registries
    type: Microsoft.Registry.OpenContainerInitiative/Registry
    properties:
      scope: currentUser
      registries:
        lab:
          location: http://localhost:5055
```

`lab` is a registry on my computer, and I'll explain later why I need it. Running `dsc config set --what-if --file registries.dsc.yaml` produces no output but tells you what would happen. This is the part from the resource's output (full output here):

```json
{
  "beforeState": {
    "scope": "currentUser",
    "policy": false,
    "registries": { "Microsoft": { "location": "orasdscartifacts.azurecr.io" } }
  },
  "afterState": {
    "scope": "currentUser",
    "policy": false,
    "registries": { "lab": { "location": "http://localhost:5055" } }
  },
  "changedProperties": ["registries"]
}
```

If you don't specify `--what-if` you get the same output and a file in `%LOCALAPPDATA%\dsc` containing just the mapping and nothing else:

```json
{
  "registries": {
    "lab": {
      "location": "http://localhost:5055"
    }
  }
}
```

Some interesting things about the resource:

- **Set replaces entire map** - there is no delete/add of items, this is the content of the file. Note that `Microsoft` is removed from the result above as it is not present in my map. Empty map (`registries: {}`) will remove all entries from that scope. Comparison of the whole map including auth info is done and order is not checked.
- **`location` is a hostname** - can include port and `https://` prefix. HTTP is only allowed for loopback registry (that's why I could use `http://localhost:5055`). Any other http or any path/query/user info is not allowed and gives same error as http to other host: `Location must be a registry hostname, optionally with https://; HTTP is allowed only for loopback registries`
- **`local` is reserved** - if something is discovered locally it will have `local` in its list, therefore a registry cannot be named `local` (any case): `Registry friendly name 'Local' is reserved for locally discovered resources; choose a different friendly name`
- **Policy requires machine** - `policy: true` without `scope: allUsers` will give error `Policy requires scope 'allUsers'`
- **Name of the settings file is intentionally wrong** - the file is called `Microsoft.Registry.OpenContainerInitaitive.settings.json` (notice `Initaitive` instead of `Initiative`) and the policy file has the same spelling. The documentation states in so many words that this is intentional.

Does it matter? For DSC no as the resource and extension will read/write the same file. But as soon as it needs to be entered manually (script, group policy preference or some other tool that will manually deploy the policy file) a correctly spelled file will be silently ignored as a missing policy file is not an error but an empty list. So I would prefer to work with these files using `Registry` resource and not by name. I suspect that the spelling will remain. The change in #1860 was done to the type and deliberately not to the files to avoid migration for anyone who will have such file at that time.

The machine policy is the section I was thinking about when talking about the [enterprise-ready pieces][14] in the previous post. This is indeed the correct place but there is one thing missing. The policy specifies a name and not the list. So you cannot redirect the `corporate` entry in the policy file to another location but it is obvious that you can have other friendly names. You can still have your own registry alongside. So the policy solves the problem of where `corporate` points to and not the problem of which registries this machine is allowed to use. As long as it is just a registry that you look at this is ok. For install on `main` it becomes important and I would like to have an allow-list before I deploy this to non-owned machines.

## The default registry, and why it showed me nothing

From [#1872][12], there is no need to register anything to start. If there is no settings file for the current user, then the Discover extension and the resource use a default registry. This is what you get from `dsc resource get -r Microsoft.Registry.OpenContainerInitiative/Registry` on a system where there was no settings file:

```json
{"actualState":{"scope":"currentUser","policy":false,"registries":{"Microsoft":{"location":"orasdscartifacts.azurecr.io"}}}}
```

There is no entry for this. Your own settings file will override the default even if the mapping is empty. Removing the file will restore `Microsoft`.

As described in the pull request, this is a test registry and will be changed to Microsoft Artifact Registry before GA.

The registry that replies from my system is without authentication. It is an Azure Container Registry which gives an anonymous token to anyone who queries it, including the list of repositories. As of 17 December, it had 30 versions of resources in 18 repositories. Yet `dsc resource list` did not show any of them even after more than half a minute.

This is due to the registry and not DSC. The Discover extension will only show a version if there is a descriptor in the index for the architecture and operating system of the machine. Looking at the indexes, they all refer to one platform:

| Resources                                                    | Platform in the index | Platforms that have a tag in the repository                                     |
|--------------------------------------------------------------|-----------------------|---------------------------------------------------------------------------------|
| The 22 for Windows, such as `Microsoft.Windows/Registry`     | `windows/arm64`       | `windows-amd64`, `windows-arm64`                                                |
| The 7 for more platforms, such as `Microsoft.System/Process` | `linux/arm64`         | `windows-amd64`, `windows-arm64`, `darwin-amd64`, `darwin-arm64`, `linux-arm64` |
| `DSC.PackageManagement/Apt`                                  | `linux/arm64`         | `linux-arm64`                                                                   |

My system is Windows on x64. The manifest for this platform is available in all repositories (e.g., tagged as `registry-1.0.0_windows-amd64`), but there is no index referring to it. For Windows on ARM (which is what the pull requests were validated on), the same command would return the 22. For x64, the default registry is currently empty.

This is why a test registry is used and will be different when you read this. In order to demonstrate the rest of the functionality on x64, I have created a small registry on my system with the `windows-amd64` manifests and files and an index for each version that points to `windows/amd64`. This is the registry `lab` from the configuration above.

## What dsc resource list shows now

`dsc resource list` now has an additional column named [Registry column][15] right after the `RequireAdapter` column. The column displays the friendly name of the registry for a remote resource or `local` when the resource is on the machine. When `lab` is registered, there will be 29 resources from the registry besides the 6 that are on the machine, and it will take a little over a second to display. Here is an example using `dsc resource list --output-format table-no-truncate 'Microsoft.Windows/Re*'`:

```text
Type                             Kind      Version  Capabilities  RequireAdapter  Registry  Description
--------------------------------------------------------------------------------------------------------------------------------------------
Microsoft.Windows/RebootPending  Resource  0.1.0    g--------                     lab       Returns info about pending reboot.
Microsoft.Windows/Registry       Resource  1.0.0    gsw-tdW--                     lab       Manage Windows Registry keys and values
Microsoft.Windows/RegistryList   Resource  1.0.0    gswxt----                     lab       Manage multiple Windows Registry keys and values
```

For an adapted resource, the required adapter is shown as are the adapters in the registry:

```text
Type                               Kind      Version  Capabilities  RequireAdapter                      Registry  Description
----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
Microsoft.Windows/Personalization  Resource  1.0.0    gs-------     Microsoft.Windows.Adapter/Registry  lab       Controls Windows personalization settings such as accent color, light/dark mode, and transparency effects.
```

Remote resources are generated solely from metadata. The extension walks the repositories in `dsc/resource/`, iterates over tags, and gets information about the resource purely from OCI index annotations (`com.microsoft.dsc.resource.id`, `.version`, `.kind`, `.capabilities`, `.require-adapter`, `com.microsoft.dsc.publisher` and `org.opencontainers.image.description` ([Registry reference][13])). A remote resource in JSON format does not contain `path`, `directory` and `manifest` fields and has one extra field compared to a local resource:

```json
{
  "type": "Microsoft.Windows/Registry",
  "kind": "resource",
  "version": "1.0.0",
  "author": "Microsoft Corporation",
  "registry": "lab",
  "installer": "Microsoft.Registry.OpenContainerInitiative/Installer",
  "path": null,
  "schema": null,
  "manifest": null
}
```

The `installer` field indicates the extension that can retrieve the resource. This is the first indication in the output above of the part missing in this article. Nothing is fetched during listing. Same applies for schema - since the Discover extension just parses the annotations without downloading the resource manifest, there is no way to get the schema for a resource that is not present on the machine. Running `dsc resource schema -r Microsoft.Windows/Registry` results in `Resource not found: Microsoft.Windows/Registry`. If there is already a resource with same type and version on the machine then it will take precedence for both listing and invoking.

## Private registries without a token on disk

For a private registry, authentication is a secret reference, not a secret. An entry carries a `secretName` and an optional `secretVault`; omitting the vault lets the host resolve it ([Registry reference][13]):

```yaml
      registries:
        acr:
          location: myregistry.azurecr.io
          authentication:
            secretName: acr-token
            secretVault: MyVault
```

At discovery time the extension asks for the token through the reverse `secret.get` service from [PR #1827][08]. Only the reference is written to the settings file; the token itself is never persisted and is kept out of diagnostics. Anonymous access, including anonymous bearer-token negotiation, works with no authentication block at all. Bearer-token authentication is the only scheme supported.

Two things follow from that, and you can read both in the source without a registry. There has to be a Secret extension that is loaded, and DSC does not ship one: none of the built-in extensions on `main` has the `secret` capability. And the value of the secret is sent to the registry as it is, in an `Authorization: Bearer` header. There is no user name and password, so the admin account of an Azure Container Registry, or anything else you would hand to `docker login`, does not fit. The secret has to be a token that the registry itself accepts as a bearer token.

Failures are isolated per registry, per repository and per tag. An unavailable registry or a credential lookup that fails produces a sanitized warning and discovery carries on, keeping the results gathered before and after the failure. I tried that with a second registry in the map that did not answer: the list still came back with the resources of `lab`, and one line, `WARN Skipping resource metadata in registry down at _catalog: Registry transport failed`. That isolation, along with the bounded 8 MiB streaming download, the local-over-remote precedence, the adapter fallback and keeping tokens out of logs, came out of roughly a dozen issues Copilot code review raised during the pull request and fixed before merge ([PR #1828][02]). Downloads of the metadata are digest-pinned with SHA-256 and size verification, and the 8 MiB streaming limit is enforced even when there is no `Content-Length`.

The registry has to allow listing its repositories, because that is how the extension finds what is under `dsc/resource/`. For an Azure Container Registry with anonymous pull that is not a problem: the default registry is one, and it gave my anonymous request a token for its catalog.

To see the secret reference work, I made my registry `lab` private: it answers `401` to every request that does not carry the right bearer token. A Secret extension of a few lines, which returns the token from an environment variable, is all DSC needed next to it. The settings file holds the reference and nothing else:

```json
{
  "registries": {
    "lab": {
      "location": "http://localhost:5055",
      "authentication": {
        "secretName": "lab-token",
        "secretVault": "demo"
      }
    }
  }
}
```

Now `dsc resource list` will again show the same 29 resources from `lab` as before. But without the token. Even if using `--trace-level trace`. If there is an error, it will still return the list of resources present on the system, but with a message explaining what went wrong:

| What was wrong                             | What `dsc resource list` said                                                                                                                      |
|--------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------|
| No `authentication` in the entry           | `Skipping resource metadata in registry lab at _catalog: Anonymous registry authentication failed`                                                 |
| Wrong token                                | `Skipping resource metadata in registry lab at _catalog: Cannot enumerate registry repositories (HTTP 401); repository listing access is required` |
| Missing secret or missing Secret extension | `Registry discovery failed for lab: Could not retrieve a nonempty secureString registry token from the host`                                       |

And now try it against an Azure Container Registry. For this, I used the default container registry but with a token-based secret instead of anonymous. Azure Container Registry provides access tokens scoped to different areas. DSC uses a single token for everything, so depending on the scope of the token, different levels of discovery can be done:

- **Token with only catalog scope (`registry:catalog:*`)**: This allows discovery of the repositories and then fails for each of the repositories. There were 18 warnings (one for each repository): `Skipping resource metadata in registry acr at dsc/resource/microsoft.adapter.grouppolicytemplate: Registry transport failed`.
- **Token with pull permission on the repositories but no catalog scope**: Fails at the first stage with: `Cannot enumerate registry repositories (HTTP 401); repository listing access is required`.

In order to work correctly, therefore, you need a single access token with both scopes. The tokens provided by the registry had a lifetime of 20 minutes, so the Secret extension would have to get a new token and could not cache one. The two types of credentials that come to mind are not suitable. A [repository-scoped token][19] with a scope map can not even discover the catalog of a registry as documented. And the result of `az acr login --expose-token` is a [refresh token][20] which should be used as a password for a `docker login` command and needs to be exchanged for an access token (which is where you request both scopes).

The last part was not executed by me. Each token from the anonymous endpoint of the registry has only one scope, so getting a token with both scopes requires having your own registry and an identity that can list the repositories.

## Install is already there

At the time of writing this article, this chapter was titled "Deliberately half a feature" because it was just a listing and not something that could be installed. That's the state of preview.5.

The second part is available on `main`. [PR #1861][11] introduces install extensions, an [Installer extension][16] for OCI registries, and a user-specific resource cache. Here is the output of `dsc extension list` on my system:

```text
Type                                                  Version  Capabilities  Description
-----------------------------------------------------------------------------------------------------------------------------------------------------------------
Microsoft.DSC.Cache/Discover                          0.1.0    d---          Discover cached DSC resources and clean up expired and least-recently-used versions.
Microsoft.Registry.OpenContainerInitiative/Discover   0.2.0    d---          Discover DSC resource manifests in configured OCI registries.
Microsoft.Registry.OpenContainerInitiative/Installer  0.2.0    ---n          Install DSC resources from registered OCI registries into the user cache.
```

Note the new capability `n` which stands for `install`. There is no corresponding `dsc resource install` command. Instead, the resource will be pulled the first time it is needed by DSC during an invocation and stored in a user cache. I have tested it, and it works (with some interesting twists). That deserves its own post, which will be the next one. Comparison with how Bicep handles [extensions][03] and how `Install-PSResource` in [PSResourceGet][17] works will also be covered in that post.

This ties back to the previous post about [how Microsoft DSC learned to package your configurations as resources][18]. The process of packaging is being done in verifiable steps, and discovery was the first step that could be released. It allows you to look at what is available in a registry without having to execute anything from it.

What is missing from discovery is the other side of the coin, publishing. The publishing part of [RFC #1826][06] is implemented in the `DSCOras` module, which is described in the RFC as a proof of concept and not intended for release. So manually putting your own resource into your own registry with the right index and annotations for the Discover extension is still a manual process. The index of the default registry demonstrates how easy it is to mess this up.

## Conclusion

The discovery part is shaped. You can either create a registry using the `Registry` resource or the builtin one. There is a Discover extension which will read the OCI annotations for metadata and `dsc resource list` will list available resources along with the registry name but won't install anything.

Currently available preview is preview.5 (version 0.1.0) with the name `RegistryList` and a list with `main` being a map. `main` is now past all three and doesn't have anything for x64 in the default registry. This is more of an experimental thing to play with and provide feedback on rather than something to base things on. Next post will continue from listing to installation.

So which registry should you start with for DSC - Microsoft's or your own with just the resources you want?

<!-- Link reference definitions -->
[01]: https://learn.microsoft.com/powershell/dsc/overview?view=dsc-3.0
[02]: https://github.com/PowerShell/DSC/pull/1828
[03]: /how-to-publish-private-bicep-extensions-to-oci-registries/
[04]: https://github.com/PowerShell/DSC/releases/tag/v3.4.0-preview.5
[05]: https://github.com/PowerShell/DSC/releases/tag/v3.3.0
[06]: https://github.com/PowerShell/DSC/pull/1826
[07]: https://github.com/PowerShell/DSC/blob/main/docs/reference/schemas/extension/manifest/discover.md
[08]: https://github.com/PowerShell/DSC/pull/1827
[09]: https://github.com/PowerShell/DSC/pull/1854
[10]: https://github.com/PowerShell/DSC/pull/1860
[11]: https://github.com/PowerShell/DSC/pull/1861
[12]: https://github.com/PowerShell/DSC/pull/1872
[13]: https://github.com/PowerShell/DSC/blob/main/docs/reference/resources/Microsoft/Registry/OpenContainerInitiative/Registry/index.md
[14]: /no-agent-no-pull-server-no-problem-the-pieces-that-make-microsoft-dsc-enterprise-ready/
[15]: https://github.com/PowerShell/DSC/blob/main/docs/reference/cli/resource/list.md
[16]: https://github.com/PowerShell/DSC/blob/main/docs/reference/extensions/Microsoft/Registry/OpenContainerInitiative/Installer/index.md
[17]: /the-future-of-psresourceget-three-features-that-change-how-you-manage-powershell-packages/
[18]: /how-microsoft-dsc-learned-to-package-your-configurations-as-resources/
[19]: https://learn.microsoft.com/azure/container-registry/container-registry-token-based-repository-permissions
[20]: https://learn.microsoft.com/azure/container-registry/container-registry-authentication
[21]: images/oci-discovery-order.png
[22]: images/oci-secret-get.png
