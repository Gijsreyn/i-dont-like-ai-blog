---
title: "How Microsoft DSC learned to package your configurations as resources"
status: published
tags: ["Microsoft Desired State Configuration v3"]
custom_excerpt: "Microsoft DSC can now package a configuration document as a resource. Write it once, then use it by name."
feature_image: images/cover.jpg
---

I'm excited about almost everything that's posted to the [Microsoft DSC Repository][16]: most things are straightforward – a fast solution, a little new functionality or updated docs. On occasion, someone submits a pull request that alters the manner in which you build your configs. That happened last week.

Think of three different configuration files produced independently by three different teams. Each of the teams produces the same tool; each of the teams identifies the exact same two parameters; each of the teams tests the exact same service. At some point, somebody decided to copy resources from one configuration file to another in order to save time. Six months later, one team modifies one of those parameters. No learning occurs with respect to this modification in either of the two other configuration files. Eventually, nobody realizes that there is an issue related to differing behavior among certain machines.

Each configuration language will experience this same situation. There are types in Puppet that address this. Modules are offered in Bicep. Desires State Configuration (DSC), developed by Microsoft over the course of several years, had nothing to offer in regard to this problem.

On December 4th, 2026, [pull request #1838][01] authored by Steve Lee was accepted into the DSC repository. This enables you to author a configuration document, append a small manifest above it, and apply the resulting resource to other documents as such: by name (type), version number, and attributes that are checked before anything is run. DSC calls this a *configuration resource*.

![Figure 1: Pull Request #1838 Accepted Into DSC Repository on Dec. 4th, 2026][17]

In this blog post, I plan to discuss the impact of configuration resources upon you as users. First, you'll see the issues solved by using a configuration resource. Then I'll show you how to develop and deploy one, and describe what happens when it's executed. Finally, I'll list possible reasons why you might choose to avoid using a configuration resource.

> [!NOTE]
> Configuration resources do not currently exist anywhere. The current preview, v3.4.0-preview.4, was released on Dec. 1st., 2026. Only three days after being accepted into production. All testing performed against a version of the master branch that claimed to be 3.4.0-preview.5. Some details and names may be changed prior to final release.

## Issues using reusable configurations

There were three ways you could have reused a collection of resources previously. Each method had an associated “gotcha”.

The first method is Copy & Paste. It works well until the copies deviate. They always will.

The second method is using the `Microsoft.DSC/Group` resource. A group bundles resource instances together in a single document. It helps organize a document; however, the individual instances remain within that document. In addition, when DSC shows the results of all resources in the group, anyone reading those results will see how the group internally works.

The third method is using the `Microsoft.DSC/Include` resource. It allows you to reference another configuration document by path, supplies parameters to it and executes the resources in it as a single group. This brings you much closer; however, the invoking application must know where the referenced file exists. As before, it still returns the internal results.

To illustrate the difference in kitchen terms. Copy & Paste represents creating your own recipe for preparing food each time you make it. `Include` represents referencing a note stating "Go to page 42 in the Blue Cookbook found in the Kitchen." You must know where the cookbook is. What you really wanted was ordering from a menu. You order by name and quantity of people served and receive the dish. You don't get to see the kitchen.

This is exactly what Mikey Lombardi asked for in [issue #1499][02]; he was able to close this issue via the pull request:

> As an Infrastructure Engineer, I want to define a reusable configuration document that my co-workers can reference like a resource in their configuration documents, so we can provide an abstraction layer for a portion of our configuration for Readability, Composability, Maintainability.

This issue compares developing reusable configuration documents to [defined types within Puppet][04]. If you're familiar with Bicep, think of this as a module.

## A resource that functions like a Configuration Document

I tried to understand this pull request, and this is the easiest way I could describe what I came up with: a configuration resource is a named configuration document with a version and contract that DSC locates and performs operations upon as if it were any other resource.

If you've written code before, there is an even easier way to say it: **A configuration resource is a function**.

You pass parameters into it and receive data back out to the invoking application that never sees any of the local variables used during execution. Hold onto this picture throughout this article because all principles described below follow from it.

The [Documentation Explaining Resource Kinds][09] describes this in DSC terminology:

- DSC finds and manages it identically to other resources based on its version
- The input values provided by the user are mapped into those specified in the document
- The outputs from the document are treated as public state of the resource
- The user does not receive any of the outputs from resources executed within or any errors that occurred during execution

When listing configuration resources, DSC will display it with its resource kind as `configResource` along with all of the ones you're used to seeing: `resource`, `adapter`, `group`, `importer`, and `exporter`.

## Within your file

You can find an example of a greeting in the DSC repository. Below is a copy of the entire file including all twenty lines.

```yaml
$schema: https://aka.ms/dsc/schemas/vNext/bundled/configResource/configResource.json
manifest:
  type: Example/Greeting
  version: 1.0.0
  description: A Debug resource that provides a greeting.
  tags: [example, greeting]
  operations: [get, set, test]
parameters:
  greeting:
    type: string
    defaultValue: "Hello, World!"
resources:
  - name: message
    type: Microsoft.DSC.Debug/Echo
    properties:
      output: '[parameters("greeting")]'
outputs:
  greeting:
    type: string
    value: '[reference(resourceId("Microsoft.DSC.Debug/Echo", "message")).output]'
```

Most of what we see here is similar to common configuration documents. They are comprised of `parameters`, `resources`, and `outputs`; three concepts that you probably are very familiar with. There are two parts in this document that stand out.

The reference to the schema in the `$schema` section references the schema of a configuration resource; whereas the schema referenced within a configuration document references the schema of a configuration document.
The `vNext` in the url references folders that include schemas for configurations that have not yet been released.

The `manifest` represents what turns this document into a resource. Essentially, it labels:

| Property Name | Is Required | Description                                                                           |
|---------------|-------------|---------------------------------------------------------------------------------------|
| `type`        | Yes         | How users will reference this resource (Example/Greeting)                             |
| `version`     | Yes         | Version number of the resource. Allows callers to discover versions and query for it. |
| `operations`  | Yes         | At least one of `get`, `set`, and/or `test` that this resource supports               |
| `description` | No          | Used when listing resources.                                                          |
| `author`      | No          | Who wrote this hand writing.                                                          |
| `tags`        | No          | Search tags for locating it.                                                          |

There are several important guidelines concerning the manifest that are commonly misunderstood when learning about manifests.

Firstly, operations are defined and not assumed. DSC does not assume a resource has `set` capability simply because its resources inside have `set` capability. Resources inside must support every operation defined within the manifest.

Secondly, there is no schema within the manifest. DSC will infer schema automatically from the content of this file. This leads to the next obstacle, which the section *Parameters-In = Parameters-Out* explains.

Finally, naming conventions also play an important role. Only configuration resource files recognized by DSC end in `.dsc.configResource.json`, `.dsc.configResource.yaml`, or `.dsc.configResource.yml`. Furthermore, only configuration resource files located within directories being searched by DSC for resources will be considered as configuration resources. Configuration documents recognized by DSC are ignored unless they represent a definition for a configuration resource.

> [!NOTE]
> The pull request still contains descriptions referencing `.dsc.document.json` files, a `document` type, and an inline JSON Schema. Since reviewing this pull request, these names were changed. The [reference documentation][03] and source code describe exactly what was pulled into master.

## Parameters-In = Parameters-Out

Look again at the greeting shown above. The parameter is named `greeting` and is a string. The output is also named `greeting` and is likewise a string. This is intentional. Both parameters and outputs must match in terms of name and type when using this file as a resource. The reason for this requirement is that DSC creates the schema for the resource based on both parameters and outputs. If they do not correspond, DSC fails.

Why does DSC require correspondence? Think of a resource as a form. You fill-out the form(s) and then submit them. DSC fills-in the submitted form(s) with information found on your system in each of the corresponding boxes. So, when you retrieve the value of a registry entry, you receive its key, name and data in their respective boxes. Thus, your input boxes in/out must be equivalent boxes.

There are several other aspects to how DSC defines types:

- `int` is converted to `integer` and `bool` is converted to `boolean` in created schema.
- Types used securely are represented by their base types marked as `writeOnly`.
- Inner types of objects & arrays are not evaluated for properties/items.
- Defaults & constraints (for example, `allowedValues`) only affect input.
- Omitted from the final results may be outputs with conditions.

## Using it from another document

The repository contains a [Second Example][08] which utilizes the greeting. To the caller, `Example/Greeting` is simply another resource type:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
resources:
  - name: greeting
    type: Example/Greeting
    properties:
      greeting: Hello, DSC!
outputs:
  greeting:
    type: string
    value: "[reference(resourceId('Example/Greeting', 'greeting')).greeting]"
```

The property `greeting` ties into the parameter `greeting`. The caller then reads the output using `reference()` as would be done when accessing another resource and receives "Hello, DSC!" The caller will have no access to the Echo resource, nor will they have access to its parameters or variables. Again, the principle of the local variables being local applies here.

There is a second method to utilize the same file. You may pass it to `dsc config get`, `set`, `test` or `validate --file` directly and DSC will process it like any normal configuration document. At this point, the rules regarding how operations match inputs and outputs do not apply, and you will be able to view all output of every resource within. There is but one file containing two doors. Through the front door, it is a resource with a defined contract. Through the back door, it is a configuration you can test while building it.

The greeting utilizes `Microsoft.DSC.Debug/Echo` resource. As mentioned above, `Microsoft.DSC.Debug/Echo` is a resource that exists solely to help test DSC. I created something similar to real world items for the remainder of this blog post.

## Building one: Settings of TSToy

As previously stated, the issue proposes utilizing TSToy, the fictional toy-making tool provided by Tailspin Toy Co., therefore I utilized the same. TSToy stores its update settings within the registry of the current user. An example configuration resource named `TailspinToys/TSToySettings` accepts two input parameters representing whether TSToy performs auto-updates and if so, how frequently. In addition to creating two additional registry values via the [`Microsoft.Windows/Registry`][11] resource, it creates three registry values total. The third registry value, which represents the update channel that the caller cannot modify, is fixed.

Because it creates entries under `HKEY_CURRENT_USER`, you can test it without running DSC in an elevated session. The files for this blog post are available on GitHub next to the previous example. Here is `resources/tstoy.dsc.configResource.yaml`:

```yaml
$schema: https://aka.ms/dsc/schemas/vNext/bundled/configResource/configResource.json
manifest:
  type: TailspinToys/TSToySettings
  version: 1.0.0
  description: Configures how TSToy checks for updates for the current user.
  author: TailspinToys
  tags: [tstoy, windows]
  operations: [get, set, test]
parameters:
  updateAutomatically:
    type: bool
    defaultValue: true
  updateFrequency:
    type: string
    allowedValues: [daily, weekly, monthly]
    defaultValue: daily
resources:
  - name: Update automatically
    type: Microsoft.Windows/Registry
    properties:
      keyPath: HKCU\Software\TailspinToys\TSToy
      valueName: UpdateAutomatically
      valueData:
        DWord: "[if(parameters('updateAutomatically'), 1, 0)]"
  - name: Update frequency
    type: Microsoft.Windows/Registry
    properties:
      keyPath: HKCU\Software\TailspinToys\TSToy
      valueName: UpdateFrequency
      valueData:
        String: "[parameters('updateFrequency')]"
  - name: Update channel
    type: Microsoft.Windows/Registry
    properties:
      keyPath: HKCU\Software\TailspinToys\TSToy
      valueName: Channel
      valueData:
        String: stable
outputs:
  updateAutomatically:
    type: bool
    value: >-
      [equals(tryGet(coalesce(tryGet(
        reference(resourceId('Microsoft.Windows/Registry', 'Update automatically')),
        'valueData'), createObject()), 'DWord'), 1)]
  updateFrequency:
    type: string
    value: >-
      [coalesce(tryGet(coalesce(tryGet(
        reference(resourceId('Microsoft.Windows/Registry', 'Update frequency')),
        'valueData'), createObject()), 'String'), '')]
```

Two parameters and two outputs are represented with identical names and types. The outputs appear longer than they should be. I will discuss this shortly.

A simple example of the caller, `workstation.dsc.config.yaml`, follows:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
resources:
  - name: TSToy
    type: TailspinToys/TSToySettings
    properties:
      updateAutomatically: true
      updateFrequency: weekly
```

In order for DSC to locate the newly introduced resource, you need to indicate to DSC where to find it. Therefore, point `DSC_RESOURCE_PATH` at both directories `resources`, and your directory containing `dsc`, to ensure that DSC can still locate the resources that come with `dsc`. Then run:

```powershell
$env:DSC_RESOURCE_PATH = "$PWD\resources;$(Split-Path (Get-Command dsc).Source)"
dsc resource list --tags tstoy | ConvertFrom-Json | Format-Table type, kind, version, capabilities
```

```text
type kind version capabilities 
---- ---- ------- -------------- 
TailspinToys/TSToySettings configResource 1.0.0 {get, set, test} 
```

On a system that has never interacted with TSToy, a test reports a difference in both of its properties. I omitted the execution information at the beginning of each result below to keep this posting concise:

```powershell
dsc config test --file .\workstation.dsc.config.yaml -o yaml
```

```yaml
results:
- name: TSToy
  type: TailspinToys/TSToySettings
  result:
    desiredState:
      updateFrequency: weekly
      updateAutomatically: true
    actualState:
      updateFrequency: ''
      updateAutomatically: false
    inDesiredState: false
    differingProperties:
    - updateAutomatically
    - updateFrequency
```

Then `set` completes the task:

```powershell
dsc config set --file .\workstation.dsc.config.yaml -o yaml
```

```yaml
results:
- name: TSToy
  type: TailspinToys/TSToySettings
  result:
    desiredState:
      updateFrequency: weekly
      updateAutomatically: true
    actualState:
      updateFrequency: ''
      updateAutomatically: false
    inDesiredState: false
    differingProperties:
    - updateAutomatically
    - updateFrequency
```

Before and After states include outputs based upon data returned from both registry resources prior to and after. `changedProperties` includes the names of outputs that were modified. A subsequent call to `test` returns `inDesiredState:true`.

![Figure 2:The three registry values written by the set which the caller can observe](images/tstoy-registry-after-set.png)

None of the registry keys are included anywhere in any of these results. The caller requested TSToy settings and received TSToy settings.

## All outputs must survive an empty machine

You've seen the big outputs already. I did the obvious thing to get the value in my first version:

```yaml
Value: "[reference(resourceid('microsoft.windows/registry', 'update frequency')).valuedata.string]"
```

Works fine until the value doesn't exist. On an empty machine, the first `test` failed entirely:

```text
ERROR parser: member 'valuedata' not found
```

The registry resource did not report `valuedata`, since no value existed. Therefore, the output expression asked for a non-existent property (i.e., `valuedata`) and DSC stopped. Just like any other expression, outputs run on all machines, including the ones where nothing has happened yet.

[`tryGet()`][14] returns null instead of failing when asked for a non-existent property, but only accepts objects or arrays. This is why the version above uses [`coalesce()`][15] twice: once to turn a missing `valuedata` into an empty object, and again to turn a missing string into `''`. Ugly. However, it does mean that instead of failing, the resource reports drift on an empty machine.

Test your own as well, since they can also run in a state where none of the settings exist yet.

## Warning light

I think this part of the design is great. You may recall that third registry value - the update channel - no one displays in their outputs. I changed it by hand and ran the test again. First, here are the steps:

```powershell
Set-ItemProperty HKCU:\Software\TailspinToys\TSToy -name channel -value beta
DSC config test --file .\workstation.DSC.config.yaml -o yaml
```

And here were the results:

```yaml
results:
- name: TSToy
  type: TailspinToys/TSToySettings
  result:
    desiredState:
      updateAutomatically: true
      updateFrequency: weekly
    actualState:
      updateAutomatically: true
      updateFrequency: weekly
    inDesiredState: false
    differingProperties: []
```

The desired state and actual state are identical. There are no differing properties. Still, `indesiredstate` is `false`.

Think of a sealed box with a label and a warning light. The label shows what the author wanted to show you, the outputs. The light tells you whether anything inside the box has gone wrong. The light can go red while the label remains unchanged and that was the idea: hiding details doesn’t hide drift. A `test` takes every result from each resource inside account regardless if an output displays them or not.

It's exactly the same for changes and restarts. If a `set` makes some change that no output displays, then the result still contains `statechanged: true` in its execution information. Therefore, `statechanged()` in the caller will still be right. Any restart that resources inside ask for travel down the same road. Neither becomes another property in public state.

## When it goes wrong

DSC checks everything before it touches anything and the messages are clear after you know where to look.

If the `Parameters` and `outputs` don't match, DSC won't load the file as a resource. I renamed the output `updatefrequency` to `frequency` and got this:

```text
WARN Failed to load manifest: Parameters and outputs of configuration resource 'TailspinToys/TSToySettings' must declare matching schemas
ERROR Error: Resource not found: TailspinToys/TSToySettings
```

The ERROR at the bottom says the resource isn't found which is true from where DSC sits. The reason is in the warning above it. If you ever see "resource not found" for a configuration resource you just wrote, scroll up.

If a caller passes a value that violates a constraint such as `hourly` for `updatefrequency`, DSC stops running resources inside before they even start:

```text
ERROR Validation: Invalid parameters for configuration resource 'TailspinToys/TSToySettings'; check parameter types and constraints
```

Unknown properties & missing required ones stop execution similarly.

When you try to use an operation that the resource doesn't support like `DSC resource export`, or run `set` with `--what-if`:

```text
ERROR Not supported: The requested operation or what-if execution is not declared or supported by configuration resource 'TailspinToys/TSToySettings'
```

When a resource inside fails, the configuration resource fails along with it. Find out which resource was bad by enabling tracing. The trace names both type, version, source & operation of configuration resource; you can follow failure through using those values. Normal results won't display either because they never contain results of resources inside.

![Figure 3: the trace names the configuration resource, its version, its source and the operation][19]

## The guardrails

A few more rules keep the box sealed. You won't see most of them until you need them, but they're worth knowing.

- **What happens inside, stays inside.** The parameters, variables, functions, references and outputs inside a
  configuration resource don't leak out to the caller. The caller's expressions are evaluated once, in the
  caller's document, before the values go in. A string that only looks like an expression isn't evaluated a
  second time.
- **It has its own home folder.** `DSC_CONFIG_ROOT` points at the folder of the configuration resource while it
  runs, so a relative path inside it works, wherever the caller's document lives. The environment of the caller
  doesn't change.
- **No mirrors facing mirrors.** A configuration resource may use another configuration resource, but it may not
  end up using itself. DSC keeps a list of the configuration resources it is inside of, and stops when a name
  comes back on that list. That includes a loop through a group that runs in another process.
- **Secrets stay wrapped.** Secure values go to the resources inside intact, and stay out of the trace. Inside a
  configuration resource, you can't run a function on a secure value or read what is in it. An output may not
  hold a secure value.
- **No extra rights.** Nesting doesn't elevate anything. The security requirements of the resources inside are
  checked as usual.

## What it doesn't do yet

The pull request calls itself a first implementation, and it says what it leaves out:

- No `export`, `delete`, `resolve` or `invoke`, and no what-if. You saw the error above.
- No rollback. Like any configuration, when the third resource fails, the first two stay applied.
- No results of the resources inside. Through the front door you get the outputs, and that's it. Use the back
  door, running the file as a configuration, or tracing, to look inside.

Some of these may come later, and I'll keep an eye on the [releases][12].

## When to use it, and when not

Use a configuration resource when the same group of resources shows up in more than one document. You get:

- **One place to change.** Fix the setting once, and every document that uses the resource follows.
- **A version.** Callers can ask for the version they tested with, and you can rework the inside without breaking
  them, as long as the inputs and outputs stay the same.
- **Mistakes early.** Wrong types, unknown properties and broken constraints stop the run before anything changes
  on the machine.
- **Shorter documents.** A caller reads `TailspinToys/TSToySettings` with two properties instead of three registry
  resources and their expressions.
- **A clean boundary.** Callers depend on the outputs, not on how you built the inside.

Leave it alone for a configuration you only run in one place. Leave it alone when you need what-if, export or
delete, or when whoever reads the result needs to see every resource inside.

## Conclusion

Back to the three teams. Each document now has one entry for TSToy instead of three registry resources, and when
the settings change, they change in one file.

If you remember one sentence of this post, make it this one: a configuration resource is a configuration with a
name, a version and a contract, which you use like any other resource. Inputs go in, outputs come out, and the
warning light still goes red when anything inside drifts.

It isn't in a release yet, so build `main` or wait for the next preview, and try it on a resource you copy around
today. Which group of resources do you paste into every configuration document?

<!-- Link reference definitions -->
[01]: https://github.com/PowerShell/DSC/pull/1838
[02]: https://github.com/PowerShell/DSC/issues/1499
[03]: https://github.com/PowerShell/DSC/blob/main/docs/reference/schemas/configResource/configResource.md
[04]: https://help.puppet.com/core/current/Content/PuppetCore/lang_defined_types.htm
[05]: https://learn.microsoft.com/powershell/dsc/reference/resources/microsoft/dsc/include/?view=dsc-3.0
[06]: https://github.com/PowerShell/DSC/blob/main/docs/reference/resources/Microsoft/DSC/Group/index.md
[07]: https://github.com/PowerShell/DSC/blob/main/dsc/examples/config-resources/greeting.dsc.configResource.yaml
[08]: https://github.com/PowerShell/DSC/blob/main/dsc/examples/config-resource.dsc.config.yaml
[09]: https://github.com/PowerShell/DSC/blob/main/docs/concepts/resources/kinds.md
[11]: https://learn.microsoft.com/powershell/dsc/reference/resources/microsoft/windows/registry/?view=dsc-3.0
[12]: https://github.com/PowerShell/DSC/releases
[13]: https://github.com/Gijsreyn/i-dont-like-ai-blog/tree/main/posts/2026-12-06-how-microsoft-dsc-learned-to-package-your-configurations-as-resources
[14]: https://github.com/PowerShell/DSC/blob/main/docs/reference/schemas/config/functions/tryGet.md
[15]: https://github.com/PowerShell/DSC/blob/main/docs/reference/schemas/config/functions/coalesce.md
[16]: https://github.com/PowerShell/DSC
[17]: images/pull-request-1838.png
[18]: images/tstoy-registry-after-set.png
[19]: images/tstoy-trace.png
