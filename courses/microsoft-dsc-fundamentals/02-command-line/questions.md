# The DSC command line: three questions

The three questions at the end of lesson 2 of *The fundamentals of Microsoft DSC*. They go a step
further than the lesson: each one is answered by the help of a command. Try each one with the help
option before you open its answer.

## 1. How do you list only the resources whose type starts with Microsoft.Windows?

<details>
<summary>Answer</summary>

Give `dsc resource list` the name to look for. A star stands for any text:

```powershell
dsc resource list 'Microsoft.Windows/*'
```

`dsc resource list --help` shows it as `[RESOURCE_NAME]`, an argument that filters the list, and
its default is `*`: every resource. Put the name in quotes, so your shell leaves the star alone.

</details>

## 2. How do you find a resource by a word in its description?

<details>
<summary>Answer</summary>

With the description option of `dsc resource list`:

```powershell
dsc resource list --description registry
```

It lists every resource whose description has that word, also when its type does not: the
resource for environment variables says it stores them "in the Windows registry". Capitals do not
matter. `dsc resource list --help` has two more filters like it: `--tags` and `--adapter`.

</details>

## 3. How do you make DSC write its trace messages as JSON?

<details>
<summary>Answer</summary>

With the trace format, right behind `dsc`, as the trace level:

```powershell
dsc --trace-level info --trace-format json resource get --resource Microsoft/OSInfo
```

Each message is then one line of JSON, with its time, its level, and its text. The trace format is
an option of `dsc` itself, like the trace level: `dsc --help` lists it. At the end of the command
DSC refuses it: `error: unexpected argument '--trace-format' found`.

</details>
