<#
.SYNOPSIS
    Runs the linters of this repository: the checks that read its files and say what is wrong in them.

.DESCRIPTION
    A linter is a script in the folder tools/lint, and its name is the name of that file: tools/lint/links.ps1 is
    the linter links. This script finds them, runs them and shows what they found, in the same way for each. The
    workflow Lint does the same for a pull request, with a job for every linter. Nothing here reaches a site.

    To add a linter, add a file. Nothing else has to change, not this script and not the workflow. The file:

    - has a name in lower case letters, digits and hyphens, and a .SYNOPSIS that says what it looks for;
    - is started in the root of the repository, and brings the tool it needs when that is not there yet;
    - returns a finding for everything that is wrong, and nothing else:

          [pscustomobject] @{
              Severity = 'error'               # or 'warning', which is shown and does not fail
              File     = 'posts/a-post/index.md'   # from the root of the repository, with forward slashes
              Line     = 12                    # 0 when the finding is about the whole file
              Column   = 3                     # 0 when it is about the whole line
              Message  = 'What is wrong, and with what'
          }

    - says what it likes with Write-Information, and throws when it could not do its work at all;
    - may take the switch -Offline, which it then gets when this script got it;
    - may take -Path, the files to look at, from the root of the repository with forward slashes. It then gets
      them when this script got -Changed, and looks at those and no others. A linter without -Path looks at
      everything, and only its findings in those files are shown.

    The findings are shown as lines here, and in a workflow also as annotations on the lines of the pull request
    and as a table in the summary of the run. One error makes the run fail.

.EXAMPLE
    ./lint.ps1

    Runs every linter.

.EXAMPLE
    ./lint.ps1 links

    Runs the linter links and no other.

.EXAMPLE
    ./lint.ps1 -Offline

    Runs every linter without the internet: a linter that has -Offline skips what needs it.

.EXAMPLE
    ./lint.ps1 -Changed

    Runs every linter over the files that differ from the branch main: the ones that a pull request of this
    branch adds or changes, committed or not, and the new files that git does not have yet. What was wrong
    before, in a file that is not touched, is left out. The workflow Lint does this for a pull request.

    A link in another file to a file that was removed or renamed is not seen that way. ./lint.ps1 without
    -Changed looks at everything.

.EXAMPLE
    ./lint.ps1 -List

    Returns the names of the linters. The workflow Lint makes its jobs from this.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    # The linters to run. Defaults to all of them.
    [Parameter(Position = 0, ParameterSetName = 'Run')]
    [string[]] $Name,

    # Do not use the internet. Passed on to the linters that have this switch.
    [Parameter(ParameterSetName = 'Run')]
    [switch] $Offline,

    # Only the files that differ from -Base: what a pull request of this branch adds or changes.
    [Parameter(ParameterSetName = 'Run')]
    [switch] $Changed,

    # The branch or commit that -Changed compares with, from where this branch began. Defaults to main.
    [Parameter(ParameterSetName = 'Run')]
    [string] $Base = 'main',

    # Return the names of the linters and run nothing.
    [Parameter(Mandatory, ParameterSetName = 'List')]
    [switch] $List
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$InformationPreference = 'Continue'

# A linter is a file whose name can be the name of a job: nothing in it that a shell or a workflow reads as more.
$folder = Join-Path -Path $PSScriptRoot -ChildPath 'tools/lint'
$linters = @(
    Get-ChildItem -LiteralPath $folder -Filter '*.ps1' -File -ErrorAction SilentlyContinue |
        Where-Object -FilterScript { $_.BaseName -cmatch '^[a-z0-9][a-z0-9-]*$' } |
        Sort-Object -Property BaseName
)

if ($List) {
    $linters.BaseName
    return
}

if ($Name) {
    $unknown = @($Name | Where-Object -FilterScript { $_ -notin $linters.BaseName })
    if ($unknown) {
        throw "There is no linter $($unknown -join ', '). There is: $($linters.BaseName -join ', ')."
    }
    $linters = @($linters | Where-Object -FilterScript { $_.BaseName -in $Name })
}
if (-not $linters) {
    throw "There is no linter in $folder."
}

# The files that differ, from the root of the repository: what differs from where this branch began from $Base,
# committed or not, and the new files that git does not have yet. A file that was removed is not there to read.
$changedFiles = @()
if ($Changed) {
    if (-not (Get-Command -Name 'git' -ErrorAction SilentlyContinue)) {
        throw '-Changed asks git which files differ, and git is not installed.'
    }
    Push-Location -LiteralPath $PSScriptRoot
    try {
        $fork = @(& git merge-base $Base HEAD 2> $null) | Select-Object -First 1
        if ($LASTEXITCODE -ne 0 -or -not $fork) {
            throw "git finds no commit that this branch and $Base have in common. Is $Base known here, with its history?"
        }
        $differ = @(& git -c core.quotePath=false diff --name-only --diff-filter=d $fork --)
        if ($LASTEXITCODE -ne 0) {
            throw "git could not say which files differ from $Base."
        }
        $new = @(& git -c core.quotePath=false ls-files --others --exclude-standard)
        if ($LASTEXITCODE -ne 0) {
            throw 'git could not say which files are new.'
        }
        $changedFiles = @($differ + $new | Sort-Object -Unique)
    }
    finally {
        Pop-Location
    }

    Write-Information -MessageData "Only the files that differ from ${Base}: $($changedFiles.Count)."
    foreach ($file in $changedFiles) {
        Write-Information -MessageData "  $file"
    }
}

$inWorkflow = $env:GITHUB_ACTIONS -eq 'true'

function ConvertTo-WorkflowText {
    # What a workflow command of GitHub may hold as its text, and with -Property as one of its values.
    param([string] $Text, [switch] $Property)

    $Text = $Text.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
    if ($Property) {
        $Text = $Text.Replace(':', '%3A').Replace(',', '%2C')
    }
    $Text
}

$errors = 0
$summary = [System.Collections.Generic.List[string]]::new()

foreach ($linter in $linters) {
    $name = $linter.BaseName
    Write-Information -MessageData ''
    Write-Information -MessageData "--- $name"

    $parameters = (Get-Command -Name $linter.FullName).Parameters
    $arguments = @{}
    if ($Offline -and $parameters.ContainsKey('Offline')) {
        $arguments['Offline'] = $true
    }

    # A linter that takes the files to look at gets them. Of one that does not, only the findings in them count.
    $onlyChanged = $false
    if ($Changed) {
        if ($parameters.ContainsKey('Path')) {
            $arguments['Path'] = $changedFiles
        }
        else {
            $onlyChanged = $true
        }
    }

    # A linter that fails is a finding too, so that the linters after it still run.
    Push-Location -LiteralPath $PSScriptRoot
    try {
        $returned = @(& $linter.FullName @arguments)
    }
    catch {
        # Shown whatever files differ: it is about the linter, not about a file.
        $onlyChanged = $false
        $returned = @([pscustomobject] @{
                Severity = 'error'
                File     = "tools/lint/$name.ps1"
                Line     = 0
                Column   = 0
                Message  = "The linter could not do its work: $($_.Exception.Message)"
            })
    }
    finally {
        Pop-Location
    }

    $findings = foreach ($item in $returned) {
        $properties = if ($null -ne $item) { $item.PSObject.Properties.Name } else { @() }
        if ('Severity' -in $properties -and 'Message' -in $properties) {
            [pscustomobject] @{
                Severity = if ("$($item.Severity)" -eq 'warning') { 'warning' } else { 'error' }
                File     = if ('File' -in $properties) { "$($item.File)".Replace('\', '/') } else { '' }
                Line     = if ('Line' -in $properties) { [int] $item.Line } else { 0 }
                Column   = if ('Column' -in $properties) { [int] $item.Column } else { 0 }
                Message  = "$($item.Message)"
            }
        }
        elseif ($null -ne $item) {
            # Not a finding: something the linter let slip. It is shown, and does not count.
            Write-Information -MessageData "$item"
        }
    }
    $findings = @($findings | Sort-Object -Property File, Line, Column)
    if ($onlyChanged) {
        $findings = @($findings | Where-Object -FilterScript { -not $_.File -or $_.File -in $changedFiles })
    }

    foreach ($finding in $findings) {
        $place = $finding.File
        if ($finding.Line -gt 0) {
            $place += ":$($finding.Line)"
            if ($finding.Column -gt 0) {
                $place += ":$($finding.Column)"
            }
        }
        Write-Information -MessageData ('{0,-8}{1}  {2}' -f $finding.Severity, $place, $finding.Message)

        if ($inWorkflow) {
            # An annotation, which GitHub shows on that line of the pull request.
            $values = @("title=$(ConvertTo-WorkflowText -Text $name -Property)")
            if ($finding.File) {
                $values += "file=$(ConvertTo-WorkflowText -Text $finding.File -Property)"
            }
            if ($finding.Line -gt 0) {
                $values += "line=$($finding.Line)"
                if ($finding.Column -gt 0) {
                    $values += "col=$($finding.Column)"
                }
            }
            $text = ConvertTo-WorkflowText -Text $finding.Message
            Write-Information -MessageData "::$($finding.Severity) $($values -join ',')::$text"
        }
        $cells = $name, $finding.Severity, $place, $finding.Message | ForEach-Object -Process { $_.Replace('|', '\|') }
        $summary.Add("| $($cells -join ' | ') |")
    }

    $wrong = @($findings | Where-Object -Property Severity -EQ -Value 'error').Count
    $errors += $wrong
    $warnings = $findings.Count - $wrong
    Write-Information -MessageData "${name}: $wrong to fix, $warnings to look at."
}

if ($inWorkflow -and $env:GITHUB_STEP_SUMMARY) {
    $lines = if ($summary.Count) {
        @('| Linter | What | Where | Finding |', '| --- | --- | --- | --- |') + $summary
    }
    else {
        $where = if ($Changed) { " in the $($changedFiles.Count) files that differ from $Base" } else { '' }
        @("Nothing found by $($linters.BaseName -join ', ')$where.")
    }
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $lines
}

Write-Information -MessageData ''
if ($errors) {
    throw "The linters found $errors to fix, see the lines that start with error above."
}
# The tool of a linter can end with an exit code of its own, also for what the linter then leaves out. A step of a
# workflow ends with the last exit code there was, so without this the job fails while nothing is wrong.
$global:LASTEXITCODE = 0
Write-Information -MessageData 'The linters found nothing to fix.'

# The findings decide, not the tool a linter ran last: mlc ends with 1 for a warning too, and a step of a workflow
# fails on that.
exit 0
