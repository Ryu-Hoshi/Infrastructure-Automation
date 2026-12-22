# Each case has one expected diagnostic. Calendar checks are semantic only.
$fixtures = "$PSScriptRoot/../fixtures/v1"
function New-Case($Label, $Json, $Failure = '', $Semantic = $false) {
    [pscustomobject]@{ Label = $Label; Json = $Json; Failure = $Failure
        SchemaValid = (!$Failure -or $Semantic) }
}
foreach ($file in Get-ChildItem $fixtures -Filter '*.json' -File) {
    New-Case $file.Name (Get-Content $file.FullName -Raw -Encoding UTF8)
}
foreach ($file in Get-ChildItem "$fixtures/invalid" -Filter '*.json' -File) {
    New-Case $file.Name (Get-Content $file.FullName -Raw -Encoding UTF8) $file.BaseName
}
$sample = ConvertFrom-ObservationJson (Get-Content "$fixtures/performance.json" -Raw)
$absent = ConvertFrom-ObservationJson (Get-Content "$fixtures/unavailable.json" -Raw)
function Edit-Case($Label, $Changes, $Failure = '', $Base = $sample, $Semantic = $false) {
    $record = $Base.PSObject.Copy()
    foreach ($key in $Changes.Keys) {
        Add-Member -InputObject $record -NotePropertyName $key -NotePropertyValue $Changes[$key] -Force
    }
    New-Case $Label (ConvertTo-Json -InputObject $record -Compress) $Failure $Semantic
}
foreach ($baseRecord in $sample,$absent) {
    foreach ($key in $baseRecord.PSObject.Properties.Name) {
        $record = $baseRecord.PSObject.Copy()
        $record.PSObject.Properties.Remove($key)
        New-Case "missing $key ($($baseRecord.status))" (ConvertTo-Json $record -Compress) $key
    }
}
foreach ($key in 'observedAtUtc','collectedAtUtc') {
    Edit-Case "$key leap day" @{$key='2024-02-29T23:59:59Z'}
    Edit-Case "$key invalid leap day" @{$key='2025-02-29T12:00:00Z'} $key $sample $true
    Edit-Case "$key April 31" @{$key='2026-04-31T00:00:00Z'} $key $sample $true
    foreach ($bad in '0000-01-01T00:00:00Z','2025-13-01T00:00:00Z','2026-01-01T24:00:00Z',
        '2026-01-01T00:60:00Z','2026-01-01T00:00:60Z','2026-01-01T00:00:00+00:00',"2026-01-01T00:00:00Z`n") {
        Edit-Case "$key bad $bad" @{$key=$bad} $key
    }
}
Edit-Case 'unknown observation time' @{observedAtUtc=$null}
Edit-Case 'missing collection time' @{collectedAtUtc=$null} collectedAtUtc
foreach ($bad in "id`n","id`r`n",' id','id ','a b','',('a'*129),$null) {
    Edit-Case 'invalid source instance' @{sourceInstance=$bad} sourceInstance
}
Edit-Case 'max id' @{sourceAssetId=('a'*128)}
Edit-Case 'newline asset' @{sourceAssetId="asset`n"} sourceAssetId
Edit-Case 'extra' @{assetId='ambiguous'} 'Unexpected field'
Edit-Case 'unsupported status' @{status='OK'} status
Edit-Case 'false' @{value=$false}
Edit-Case 'zero' @{value=0}
Edit-Case 'negative' @{value=-0.25}
Edit-Case 'date text' @{value='2026-01-01T00:00:00Z'}
Edit-Case 'Unicode' @{value=([string][char]0x96ea + [char]::ConvertFromUtf32(0x1F30D))}
Edit-Case 'max text' @{value=('x'*256)}
Edit-Case 'max supplementary text' @{value=([char]::ConvertFromUtf32(0x1F30D)*256)}
Edit-Case 'long text' @{value=('x'*257)} value
Edit-Case 'empty text' @{value=''} value
Edit-Case 'newline text' @{value="x`n"} value
Edit-Case 'C1 text' @{value="x$([char]0x85)"} value
Edit-Case 'object' @{value=@{x=1}} value
Edit-Case 'array' @{value=@(1,2)} value
Edit-Case 'ok without quality' @{quality=$null} quality
Edit-Case 'ok with reason' @{reason='noData'} reason
Edit-Case 'unavailable with zero' @{value=0} value $absent
Edit-Case 'unavailable with quality' @{quality='good'} quality $absent
Edit-Case 'free text reason' @{reason='raw error'} reason $absent
Edit-Case 'error' @{status='error';reason='timeout'} '' $absent
Edit-Case 'not applicable' @{status='notApplicable';reason='unsupported'} '' $absent
