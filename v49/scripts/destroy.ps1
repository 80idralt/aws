# Tears down the whole Nordvik environment, in the opposite order of deploy.ps1.
# The backup bucket has versioning, so every version must be deleted
# before the data stack can delete the bucket.

Set-Location $PSScriptRoot
$bucket = "nordvik-backup-80idralt-01"

function Remove-Stack($name, $region = "eu-north-1") {
    "$(Get-Date -Format HH:mm:ss) deleting $name"
    aws cloudformation delete-stack --stack-name $name --region $region
    aws cloudformation wait stack-delete-complete --stack-name $name --region $region
    if ($LASTEXITCODE -ne 0) {
        throw "$name could not be deleted. Read the events: aws cloudformation describe-stack-events --stack-name $name --region $region"
    }
    "$(Get-Date -Format HH:mm:ss) $name deleted"
}

Remove-Stack "nordvik-budget" "us-east-1"
Remove-Stack "nordvik-overvakning"
Remove-Stack "nordvik-webb"

# Empty the backup bucket: all versions and delete markers, max 1000 per call
aws s3api head-bucket --bucket $bucket 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    "$(Get-Date -Format HH:mm:ss) emptying $bucket"
    $list = aws s3api list-object-versions --bucket $bucket --output json | ConvertFrom-Json
    # @( ) keeps it a list even when there is only one version
    $all = @(@($list.Versions) + @($list.DeleteMarkers) | Where-Object { $_ } |
        ForEach-Object { @{ Key = $_.Key; VersionId = $_.VersionId } })
    for ($i = 0; $i -lt $all.Count; $i += 1000) {
        $last = [Math]::Min($i + 999, $all.Count - 1)
        $body = @{ Objects = @($all[$i..$last]); Quiet = $true } | ConvertTo-Json -Depth 3 -Compress
        [IO.File]::WriteAllText("$env:TEMP\nordvik-delete.json", $body)
        aws s3api delete-objects --bucket $bucket --delete "file://$env:TEMP\nordvik-delete.json" | Out-Null
    }
    "$(Get-Date -Format HH:mm:ss) $($all.Count) versions deleted"
}

Remove-Stack "nordvik-data"
Remove-Stack "nordvik-iam"
Remove-Stack "nordvik-natverk"

""
"Everything is deleted. Check that nothing costs money:"
aws cloudformation list-stacks --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE DELETE_FAILED `
    --query "StackSummaries[?starts_with(StackName,'nordvik')].StackName" --output text
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running `
    --query "Reservations[].Instances[?Tags[?Value=='nordvik-web']].InstanceId" --output text