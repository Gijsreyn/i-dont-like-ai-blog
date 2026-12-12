---
title: "A first look at OCI registry discovery in Microsoft DSC"
status: draft            # published puts the post on the site
tags: ["Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "Microsoft DSC v3.4.0-preview.5 can now list resources published in OCI registries like Azure Container Registry without installing them. A first look at the Discover extension and the RegistryList resource from PR #1828 — discovery only, no install yet."       # shown in lists instead of the first words of the post
# feature_image: images/cover.png
# featured: true
feature_image: images/cover.jpg
---

If you wish to determine which DSC resources exist, Microsoft DSC has always provided only one truthful response: the ones already present (installed) on the box. Using PowerShell DSC the [PowerShell Gallery][01] option was used to download modules from the Internet. Microsoft DSC v3 resources do not currently contain a Gallery of their own; therefore, prior to this update there was no method to inquire as to availability elsewhere.

A merged pull request changes the first half of that. [PR #1828][02] adds OCI registry discovery and a `RegistryList` resource, so `dsc` can list resources that are published in OCI container registries, such as Azure Container Registry, without installing them. It is the same OCI path that Bicep extensions already take, which I wrote about in [how to publish private Bicep extensions to OCI registries][03].

Before continuing there are two important points. First, this was shipped as a pre-release, [v3.4.0-preview.5 of 2026-12-08][04], and not in the most recent stable release, [v3.3.0 of 2026-09-17][05]. Second, all new functionality contains version 0.1.0, so please view everything here as early-stage development. Lastly, this is simply discovery. You will be able to see what is offered in a registry but you cannot install anything yet.

This post looks at:

- What shipped in v3.4.0-preview.5, and where it sits in the resource-packaging design.
- How to point DSC at a registry with the `RegistryList` resource.
- What `dsc resource list` shows once a registry is configured.
- How private registries authenticate without a token on disk.
- Why only the discovery half shipped, and what is still missing.

## The gallery DSC never had

Microsoft DSC is a command-line tool that executes resources and then exits. Resources must reside on your machine in order for `dsc` to execute them, and finding resources means you need to find either modules or manifests manually – there is no "Index" to query.

PR #1828 addresses the finding aspect of an answer. It does not address adding a Gallery in terms of a single host service. Rather it instructs `dsc` how to discover from configured OCI registries you are using – which is where the packaging RFC is headed. The design itself, [RFC #1826][06], includes platform-specific resource packages, shared implementation ZIP files, a user-specific `resourceCache` for installed versions and a `DSCOras` PowerShell module for publish, discover and acquire that it refers to as a "proof-of-concept" and clearly states is not intended to be released.

## What shipped in v3.4.0-preview.5

The pull request adds two built-in components that install with DSC on every platform ([PR #1828][02]):

- `Microsoft.Registry.OpenContainerInitiative/Discover`, a Discover extension, version 0.1.0.
- `Microsoft.Registry.OpenContainerInitiative/RegistryList`, a resource, version 0.1.0.

The pull request also creates a *network* Discover extension. The extension manifest schema receives a new [`discover.network` boolean][07] field which defaults to `false`. When performing a resource search, DSC first performs local manifest searches, non-network Discover extensions and installed adapters. Only if those searches result in still unresolved queries (i.e., ones that were not resolved due to missing version or required adapter) does it call out to network Discover extensions. Even though a `dsc resource list`, however, lists the network extensions after the local discovery has occurred, remote resources remain visible in the list.

![Figure 1: How DSC looks up a resource once a network Discover extension is installed][14]

It sits atop plumbing from another companion pull request. [PR #1827][08] adds a JSON-RPC `secret.get` service that reverses the flow of data. The Discover extension may request a secret by name and vault while its own invocation is still pending using that mechanism. The OCI extension uses that capability to retrieve a registry token during discovery.

![Figure 2: A registry token through the reverse secret.get request][15]

The [release notes for v3.4.0-preview.5][04] reference both #1828 and RFC #1826. It is a prerelease and was incorporated into `main` on December 5th, 2026.

## Point DSC at a registry with RegistryList

Which registries get searched is managed by the `RegistryList` resource. It writes a settings file per scope ([RegistryList reference][09]):

- `currentUser`, the default: `%LOCALAPPDATA%\dsc` on Windows, `~/.dsc` elsewhere.
- `allUsers`, which needs administrator privileges: `%ProgramData%\dsc` on Windows, `/Library/Application Support/dsc` on macOS, `/etc/dsc` on Linux.

There is also a machine policy file. When the same friendly name appears in more than one place, precedence runs all-users policy first, then current-user preference, then all-users preference. A name set by policy cannot be overridden, which is the enterprise lever: an administrator can pin the registries a machine searches and users cannot change them.

A configuration that registers a registry for the current user looks like this. Each entry has a friendly name and an HTTPS `location`:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
resources:
  - name: My registries
    type: Microsoft.Registry.OpenContainerInitiative/RegistryList
    properties:
      scope: currentUser
      registries:
        - name: example
          location: https://orasdscartifacts.azurecr.io
```

[WRITER INPUT NEEDED: confirm the exact property names and shape of a `registries` entry by running `dsc resource set` against v3.4.0-preview.5; the reference describes a list keyed by friendly name but I have not verified the literal field names in a run.]

A few behaviors are worth knowing before you rely on it:

- **Set replaces the entire list of atoms atomically.** Set requires an array of registries that cannot be null; an empty array will clear the list for that scope. Test does a full comparison to test whether the complete list (order and authentication fields) has changed, which would require a new replacement. What-if will check the same requirements as set and what-if as it relates to a setting being required for all users.
- **`Location` is HTTPS unless you are using a loop back registry** plain HTTP is permitted. Path names, query strings, user info and anything else added to the path are rejected.
- **`local` is reserved.** When a locally registered resource appears in your list, it always says "local", therefore do not use local (in any form) as a registry friendly name.
- **The correct settings filename was intentionally misspelled.** The file is `Microsoft.Registry.OpenContainerInitaitve.settings.json`, where Initaitve contains two i's. As stated in the PR, the intent is to preserve the original spelling of both the settings file and policy file.

[WRITER INPUT NEEDED: your view on whether the deliberately misspelled filename (`OpenContainerInitaitive`) is a problem in practice, and a guess at whether it gets fixed before GA.]

## What dsc resource list shows now

`dsc resource list` gains a [Registry column][10], placed after `RequireAdapter`. It shows the registry friendly name for a remote resource, or `local` for one discovered on the machine.

The remote entries are built from metadata only. The extension enumerates repositories under `dsc/resource/`, pages through the tags, and reads resource details exclusively from OCI index annotations: `com.microsoft.dsc.resource.id`, `.version`, `.kind`, `.capabilities`, `.require-adapter`, plus `com.microsoft.dsc.publisher` and `org.opencontainers.image.description`. It lists only versions that have a descriptor for the current OS and architecture ([RegistryList reference][09] and [PR #1828][02]).

Nothing executable is fetched. The implementation ZIP stays in the registry, so an uninstalled remote resource cannot be invoked. Its embedded schema is still readable without running anything, including without invoking an adapter for an adapted resource. And if a resource of the same type and version is installed locally, the local one wins for both listing and invocation ([PR #1828][02]).

The author validated this end to end: an anonymous `dsc resource list` against `orasdscartifacts.azurecr.io` returned eight resources, including the adapted `Microsoft.Windows/Personalization` with its required adapter ([PR #1828, Validation][02]). Whether that registry is reachable from a reader's machine is not stated in the PR.

[WRITER INPUT NEEDED: install v3.4.0-preview.5, configure a registry with `RegistryList`, run `dsc resource list`, and show the real table with the Registry column. Note whether the anonymous `orasdscartifacts.azurecr.io` registry works from your machine.]

[WRITER INPUT NEEDED: show the failure paths worth a screenshot: invoking an uninstalled remote resource, reading the embedded schema of a remote resource, and the reserved-name error when you call a registry `local`.]

## Private registries without a token on disk

For a private registry, authentication is a secret reference, not a secret. An entry carries a `secretName` and an optional `secretVault`; omitting the vault lets the host resolve it ([RegistryList reference][09]):

```yaml
      registries:
        - name: acr
          location: https://myregistry.azurecr.io
          authentication:
            secretName: acr-token
            secretVault: MyVault
```

At discovery time the extension asks for the token through the reverse `secret.get` service from [PR #1827][08]. Only the reference is written to the settings file; the token itself is never persisted and is kept out of diagnostics. Anonymous access, including anonymous bearer-token negotiation, works with no authentication block at all. Bearer-token authentication is the only scheme supported.

Failures are isolated per registry, per repository and per tag. An unavailable registry or a credential lookup that fails produces a sanitized warning and discovery carries on, keeping the results gathered before and after the failure. That isolation, along with the bounded 8 MiB streaming download, the local-over-remote precedence, the adapter fallback and keeping tokens out of logs, came out of roughly a dozen issues Copilot code review raised during the pull request and fixed before merge ([PR #1828][02]). Downloads of the metadata are digest-pinned with SHA-256 and size verification, and the 8 MiB streaming limit is enforced even when there is no `Content-Length`.

[WRITER INPUT NEEDED: try a private Azure Container Registry with a secret reference, since this audience is Azure-heavy, and report whether the repository catalog-enumeration requirement is a problem on ACR.]

[WRITER INPUT NEEDED: your view on the machine-policy design, admin-enforced registries that users cannot override, from the enterprise-readiness angle of the earlier post on [the pieces that make Microsoft DSC enterprise-ready][11].]

## Deliberately half a feature

This is a catalog, not a package manager. There is no download of implementation ZIPs, no install step, and no way to invoke a remote resource you have not installed. The acquisition and publishing side of RFC #1826 lives in the `DSCOras` module, which the RFC labels a proof-of-concept not meant to ship, so there is no `dsc resource install` yet ([RFC #1826][06]). Action and manifest-list payloads are not read for remote metadata either, and a registry has to allow repository catalog enumeration under `dsc/resource/` and follow the RFC artifact layout for any of this to work.

Shipping discovery before acquisition is the cautious order for a feature that pulls content from a network. You can see and inspect a resource, including its schema, without executing anything, which keeps the risky part, running code from a registry, out of this release entirely. It connects to the earlier post on [how Microsoft DSC learned to package your configurations as resources][12]: the packaging story is being built one verifiable step at a time.

[WRITER INPUT NEEDED: your opinion on whether a catalog without an install command is useful today, and what the acquisition story should look like, compared with how Bicep publishes extensions to OCI registries and what PSResourceGet does for PowerShell. See the posts on [publishing private Bicep extensions][03] and [the future of PSResourceGet][13].]

## Conclusion

In summary, the shape has been established: Configure your registries using `RegistryList`, Allow a network-based 'Discover' Extension to read metadata from OCI annotations, and View remote Resources in `dsc resource list` with a new Registry Column; All of these items may be accomplished without having to first install anything, and since both parts are currently at version 0.1.0 in Pre-release, this is something to test in a Lab environment, but should not be relied upon in Production environments.

[WRITER INPUT NEEDED: a closing question to the reader in your usual style, for example which registry they would point DSC at first.]

<!-- Link reference definitions -->
[01]: https://learn.microsoft.com/powershell/dsc/overview?view=dsc-3.0
[02]: https://github.com/PowerShell/DSC/pull/1828
[03]: /how-to-publish-private-bicep-extensions-to-oci-registries/
[04]: https://github.com/PowerShell/DSC/releases/tag/v3.4.0-preview.5
[05]: https://github.com/PowerShell/DSC/releases/tag/v3.3.0
[06]: https://github.com/PowerShell/DSC/pull/1826
[07]: https://github.com/PowerShell/DSC/blob/main/docs/reference/schemas/extension/manifest/discover.md
[08]: https://github.com/PowerShell/DSC/pull/1827
[09]: https://github.com/PowerShell/DSC/blob/main/docs/reference/resources/Microsoft/Registry/OpenContainerInitiative/RegistryList/index.md
[10]: https://github.com/PowerShell/DSC/blob/main/docs/reference/cli/resource/list.md
[11]: /no-agent-no-pull-server-no-problem-the-pieces-that-make-microsoft-dsc-enterprise-ready/
[12]: /how-microsoft-dsc-learned-to-package-your-configurations-as-resources/
[13]: /the-future-of-psresourceget-three-features-that-change-how-you-manage-powershell-packages/
[14]: images/oci-discovery-order.png
[15]: images/oci-secret-get.png
