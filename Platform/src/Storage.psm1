#requires -Version 5.1
Import-Module "$PSScriptRoot/Observation.psm1" -ErrorAction Stop
Import-Module "$PSScriptRoot/CollectionRun.psm1" -ErrorAction Stop
$script:stores = [Runtime.CompilerServices.ConditionalWeakTable[object,object]]::new()
$script:utf8 = [Text.UTF8Encoding]::new($false,$true)
$script:invariant = [cultureinfo]::InvariantCulture

function Get-State($Store) {
    $state = $null
    if (!$script:stores.TryGetValue($Store,[ref]$state)) { throw 'Unknown store handle. Reopen the store.' }
    $state
}

# Decimal is the common numeric domain. Never round unsupported inputs into it.
function ConvertTo-Measurement($Value) {
    if ($null -eq $Value -or $Value -is [bool]) { return $Value }
    if ($Value -is [string]) {
        $null = $script:utf8.GetByteCount($Value)
        return $Value
    }
    if ($Value -is [double] -or $Value -is [single]) {
        $digits = if ($Value -is [single]) { 'G7' } else { 'G15' }
        $text = $Value.ToString($digits,$script:invariant)
        $number = [decimal]::Parse($text,[Globalization.NumberStyles]::Float,$script:invariant)
        $back = [Convert]::ChangeType($number.ToString('G29',$script:invariant),$Value.GetType(),$script:invariant)
        if (!$Value.Equals($back)) { throw 'Unsupported measurement precision.' }
        return $number
    }
    [decimal]::Parse($Value.ToString($script:invariant),$script:invariant)
}

function Test-SameRecord($A,$B) {
    if (@($A.PSObject.Properties).Count -ne @($B.PSObject.Properties).Count) { return $false }
    foreach ($field in $A.PSObject.Properties) {
        $key = $field.Name
        $other = $B.PSObject.Properties[$key]
        if (!$other) { return $false }
        if ($field.Value -is [int] -or $field.Value -is [long]) {
            if ($null -eq $other.Value -or [long]$field.Value -ne [long]$other.Value) { return $false }
        } elseif (![object]::Equals($field.Value,$other.Value)) { return $false }
    }
    return $true
}

function Merge-Batch($State,$Collection) {
    if ($Collection.Runs -isnot [array] -or $Collection.Observations -isnot [array] -or !$Collection.Runs.Count) {
        throw 'Expected a collection with a nonempty Runs array and an Observations array.'
    }
    $result = [pscustomobject]@{
        Submitted=$Collection.Runs.Count + $Collection.Observations.Count
        Inserted=0; Skipped=0; Conflicting=0; Invalid=0; Outcome='Rejected'
    }
    $next = @{ Runs=$State.Runs.Clone(); Observations=$State.Observations.Clone() }
    $batchRuns = [hashtable]::new([StringComparer]::Ordinal)
    $targets = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($kind in 'Runs','Observations') {
        foreach ($item in $Collection.$kind) {
            try {
                if ($kind -eq 'Runs') {
                    Assert-CollectionRun $item
                    $row = $item.PSObject.Copy()
                    $id = $row.runId
                    $batchRuns[$id] = $row
                    $targets[$id] = [hashtable]::new([StringComparer]::Ordinal)
                } else {
                    Assert-Observation $item
                    $row = $item.PSObject.Copy()
                    $row.value = ConvertTo-Measurement $row.value
                    $id = $row.observationId
                    $run = $batchRuns[$row.runId]
                    if (!$run -or $row.source -cne $run.source -or $row.sourceInstance -cne $run.sourceInstance) {
                        throw 'Missing or inconsistent run.'
                    }
                    $targets[$row.runId][$row.sourceAssetId] = $true
                }
            } catch {
                $result.Invalid++
                continue
            }
            if ($next[$kind].ContainsKey($id)) {
                if (Test-SameRecord $row $next[$kind][$id]) { $result.Skipped++ }
                else { $result.Conflicting++ }
            } else {
                $next[$kind][$id] = $row
            }
        }
    }
    # Avoid reporting a secondary population error for an already rejected record.
    if ($result.Invalid -or $result.Conflicting) { return @{ Result=$result } }
    # A replay may add a metric but cannot replace a target in an existing run.
    foreach ($saved in $State.Observations.Values) {
        if ($targets.ContainsKey($saved.runId)) { $targets[$saved.runId][$saved.sourceAssetId] = $true }
    }
    foreach ($run in $batchRuns.Values) {
        if ($targets[$run.runId].Count -ne $run.observedCount) {
            $result.Invalid++
            if ($State.Runs.ContainsKey($run.runId)) { $result.Skipped-- }
        }
    }
    if (!$result.Invalid -and !$result.Conflicting) {
        $result.Inserted = $result.Submitted - $result.Skipped
        $result.Outcome = if ($result.Inserted) { 'Published' } else { 'Unchanged' }
    }
    @{ Result=$result; Data=$next }
}

function Get-Digest([string]$Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($script:utf8.GetBytes($Text))) }
    finally { $sha.Dispose() }
}

function ConvertFrom-StoreJson($Text) {
    if ($PSVersionTable.PSVersion.Major -eq 5) { ConvertFrom-Json -InputObject $Text }
    else { ConvertFrom-Json -InputObject $Text -DateKind String }
}

function Read-Snapshot($State) {
    $text = [IO.File]::ReadAllText($State.Path,$script:utf8)
    $envelope = ConvertFrom-StoreJson $text
    if ($envelope.format -isnot [string] -or $envelope.format -cne 'gch-1' -or
        $envelope.sha256 -isnot [string] -or $envelope.payload -isnot [string] -or
        @($envelope.PSObject.Properties).Count -ne 3 -or
        $envelope.sha256 -cne (Get-Digest $envelope.payload)) { throw 'Invalid snapshot format or checksum.' }
    $batch = ConvertFrom-StoreJson $envelope.payload
    if ($batch.Runs -isnot [array] -or $batch.Observations -isnot [array] -or
        @($batch.PSObject.Properties).Count -ne 2) { throw 'Invalid snapshot arrays.' }
    foreach ($row in $batch.Observations) {
        if ($row.value -is [System.Management.Automation.PSCustomObject]) {
            $n = $row.value.decimal
            if ($n -isnot [string] -or @($row.value.PSObject.Properties).Count -ne 1) { throw 'Invalid stored number.' }
            $row.value = [decimal]::Parse($n,[Globalization.NumberStyles]::Float,$script:invariant)
            if ($row.value.ToString('G29',$script:invariant) -cne $n) { throw 'Invalid decimal encoding.' }
        } elseif ($null -ne $row.value -and $row.value -isnot [string] -and $row.value -isnot [bool]) {
            throw 'Invalid stored measurement encoding.'
        }
    }
    if ($batch.Runs.Count -or $batch.Observations.Count) {
        $merged = Merge-Batch $State $batch
        if ($merged.Result.Outcome -ne 'Published' -or $merged.Result.Skipped) { throw 'Invalid persisted collection.' }
        $State.Runs = $merged.Data.Runs
        $State.Observations = $merged.Data.Observations
    }
    $State.Digest = Get-Digest $text
}

function Write-Snapshot($State,$Data) {
    $rows = foreach ($row in $Data.Observations.Values) {
        $copy = $row.PSObject.Copy()
        if ($copy.value -is [decimal]) { $copy.value = @{ decimal=$copy.value.ToString('G29',$script:invariant) } }
        $copy
    }
    $payload = ConvertTo-Json -InputObject @{Runs=@($Data.Runs.Values); Observations=@($rows)} -Depth 6 -Compress
    $text = ConvertTo-Json -InputObject @{format='gch-1'; sha256=(Get-Digest $payload); payload=$payload} -Compress
    $path = $State.Path
    $temp = "$path.$([guid]::NewGuid()).gch-tmp"
    try {
        [IO.File]::WriteAllText($temp,$text,$script:utf8)
        if ($State.Digest) {
            if ((Get-Digest ([IO.File]::ReadAllText($path,$script:utf8))) -cne $State.Digest) {
                throw 'Snapshot changed. Reopen before publishing.'
            }
            [IO.File]::Replace($temp,$path,[System.Management.Automation.Language.NullString]::Value)
        } else { [IO.File]::Move($temp,$path) }
        $State.Digest = Get-Digest $text
    } finally {
        [IO.File]::Delete($temp)
    }
}

function New-GCHDataStore {
    [CmdletBinding()]
    param([ValidateSet('Memory','Json')][string]$Provider='Memory',[string]$Path)
    $ErrorActionPreference = 'Stop'
    $state = @{
        Runs=[hashtable]::new([StringComparer]::Ordinal)
        Observations=[hashtable]::new([StringComparer]::Ordinal)
    }
    if ($Provider -eq 'Json') {
        if (!$Path -or $Path -match '^[\\/]{2}') { throw 'Specify a local file path.' }
        $state.Path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if ($state.Path -notmatch '^[A-Za-z]:\\') { throw 'Expected a local drive.' }
        if ([IO.File]::Exists($state.Path)) {
            try { Read-Snapshot $state }
            catch { throw "Cannot load snapshot. $($_.Exception.Message)" }
        }
        else {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($state.Path))
            Write-Snapshot $state $state
        }
    } elseif ($Path) { throw 'Path applies only to Json.' }
    $handle = [pscustomobject]@{Provider=$Provider;Path=$state.Path}
    $script:stores.Add($handle,$state)
    $handle
}

function Publish-GCHCollection {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Store,[Parameter(Mandatory)]$Collection)
    $ErrorActionPreference = 'Stop'
    $state = Get-State $Store
    $merged = Merge-Batch $state $Collection
    if ($merged.Result.Inserted) {
        if ($state.Path) { Write-Snapshot $state $merged.Data }
        $state.Runs = $merged.Data.Runs
        $state.Observations = $merged.Data.Observations
    }
    $merged.Result
}

function Find-Record($Store,$Kind,$Filters,$Times) {
    $state = Get-State $Store
    foreach ($key in $Times.Keys) {
        if ($Filters.ContainsKey($key)) {
            try { $null = [datetime]::ParseExact($Filters[$key],"yyyy-MM-dd'T'HH:mm:ss'Z'",$script:invariant) }
            catch { throw "Invalid UTC boundary $key." }
        }
    }
    :records foreach ($row in $state[$Kind].Values) {
        foreach ($key in 'Source','SourceInstance','SourceAssetId','Name','RunId','Status','Completeness') {
            if ($Filters.ContainsKey($key) -and $row.$key -cne $Filters[$key]) { continue records }
        }
        if ($Filters.ContainsKey('CollectionStatus') -and $state.Runs[$row.runId].status -cne $Filters.CollectionStatus) {
            continue
        }
        foreach ($key in $Times.Keys) {
            if (!$Filters.ContainsKey($key)) { continue }
            $time = $row.($Times[$key])
            if (!$time) { continue records }
            $comparison = [string]::CompareOrdinal($time,$Filters[$key])
            if ($key -like '*FromUtc' -and $comparison -lt 0) { continue records }
            if ($key -like '*ToUtc' -and $comparison -ge 0) { continue records }
        }
        $row.PSObject.Copy()
    }
}

function Get-GCHObservation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Store,[string]$Source,[string]$SourceInstance,[string]$SourceAssetId,
        [string]$Name,[string]$RunId,[string]$Status,[string]$CollectionStatus,
        [string]$ObservedFromUtc,[string]$ObservedToUtc,[string]$CollectedFromUtc,[string]$CollectedToUtc
    )
    $ErrorActionPreference = 'Stop'
    Find-Record $Store Observations $PSBoundParameters @{
        ObservedFromUtc='observedAtUtc'; ObservedToUtc='observedAtUtc'
        CollectedFromUtc='collectedAtUtc'; CollectedToUtc='collectedAtUtc'
    }
}

function Get-GCHCollectionRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Store,[string]$Source,[string]$SourceInstance,[string]$RunId,
        [string]$Status,[string]$Completeness,[string]$StartedFromUtc,[string]$StartedToUtc,
        [string]$CompletedFromUtc,[string]$CompletedToUtc
    )
    $ErrorActionPreference = 'Stop'
    Find-Record $Store Runs $PSBoundParameters @{
        StartedFromUtc='startedAtUtc'; StartedToUtc='startedAtUtc'
        CompletedFromUtc='completedAtUtc'; CompletedToUtc='completedAtUtc'
    }
}
Export-ModuleMember -Function New-GCHDataStore,Publish-GCHCollection,Get-GCHObservation,Get-GCHCollectionRun
