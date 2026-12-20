function Invoke-Databricks {
    # The CLI, with its answer as objects. A native command does not throw by itself.
    $answer = databricks @args --output json
    if ($LASTEXITCODE -ne 0) { throw "databricks $($args[0..1] -join ' ') ended with $LASTEXITCODE" }
    if ($answer) { $answer | Out-String | ConvertFrom-Json }
}

function Invoke-DatabricksSql {
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Catalog,
        [Parameter(Mandatory)] [string] $WarehouseId
    )
    # The API takes one statement at a time, so a file is cut at every semicolon that ends a line.
    $statements = (Get-Content -Path $Path -Raw) -split ';[ \t]*(?:\r?\n|$)' | Where-Object { $_.Trim() }
    foreach ($statement in $statements) {
        $body = @{ warehouse_id = $WarehouseId; catalog = $Catalog; statement = $statement.Trim(); wait_timeout = '50s' }
        $run = Invoke-Databricks api post /api/2.0/sql/statements --json ($body | ConvertTo-Json -Compress)
        while ($run.status.state -in 'PENDING', 'RUNNING') {
            Start-Sleep -Seconds 2
            $run = Invoke-Databricks api get "/api/2.0/sql/statements/$($run.statement_id)"
        }
        if ($run.status.state -ne 'SUCCEEDED') { throw "$($run.status.error.message)`n$statement" }

        $columns = $run.manifest.schema.columns.name
        foreach ($row in $run.result.data_array) {
            $record = [ordered]@{}
            for ($i = 0; $i -lt $columns.Count; $i++) { $record[@($columns)[$i]] = $row[$i] }
            [pscustomobject] $record
        }
    }
}

function Sync-GovernedTag {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)] [string] $Path)

    $live = @(Invoke-Databricks tag-policies list-tag-policies)
    foreach ($file in Get-ChildItem -Path $Path -Filter *.json) {
        $tag = Get-Content -Path $file -Raw | ConvertFrom-Json
        $json = $tag | ConvertTo-Json -Depth 5 -Compress
        if ($tag.tag_key -in $live.tag_key) {
            if ($PSCmdlet.ShouldProcess($tag.tag_key, 'Update governed tag')) {
                $null = Invoke-Databricks tag-policies update-tag-policy $tag.tag_key 'description,values' --json $json
            }
        }
        elseif ($PSCmdlet.ShouldProcess($tag.tag_key, 'Create governed tag')) {
            $null = Invoke-Databricks tag-policies create-tag-policy --json $json
        }
    }
}

function Sync-AbacPolicy {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Catalog
    )
    $live = @(Invoke-Databricks policies list-policies CATALOG $Catalog)
    $wanted = foreach ($file in Get-ChildItem -Path $Path -Filter *.json) {
        $json = (Get-Content -Path $file -Raw).Replace('{catalog}', $Catalog)
        $policy = $json | ConvertFrom-Json
        $policy | Add-Member -NotePropertyMembers @{ on_securable_type = 'CATALOG'; on_securable_fullname = $Catalog }
        $json = $policy | ConvertTo-Json -Depth 5 -Compress

        if ($policy.name -in $live.name) {
            if ($PSCmdlet.ShouldProcess($policy.name, "Update policy on $Catalog")) {
                $null = Invoke-Databricks policies update-policy CATALOG $Catalog $policy.name --json $json
            }
        }
        elseif ($PSCmdlet.ShouldProcess($policy.name, "Create policy on $Catalog")) {
            $null = Invoke-Databricks policies create-policy --json $json
        }
        $policy.name
    }
    foreach ($name in $live.name | Where-Object { $_ -and $_ -notin $wanted }) {
        Write-Warning "The policy $name is on $Catalog and not in the repository."
    }
}

Export-ModuleMember -Function Invoke-DatabricksSql, Sync-GovernedTag, Sync-AbacPolicy
