# Builds the whole Nordvik environment from the templates in this folder.
# Order: network, IAM, data, web, monitoring, budget.
#
# While building:   .\deploy.ps1 -AlarmEmail my@mail.se
# In production:    .\deploy.ps1 -AlarmEmail drift@nordvik.se -AdminCidr 198.51.100.0/24 -DbBackupDays 30
# New version:      .\deploy.ps1 -AlarmEmail my@mail.se -AppVersion 2
# Running it again is safe, stacks without changes are left as they are.

param(
    [Parameter(Mandatory = $true)]
    [string]$AlarmEmail,

    # Empty = my own IP right now
    [string]$AdminCidr = "",

    # 1 on the free plan, 30 in production
    [int]$DbBackupDays = 1,

    # A new number replaces the web servers one at a time (rolling update)
    [string]$AppVersion = "1"
)

Set-Location $PSScriptRoot
$env:AWS_CLI_FILE_ENCODING = "UTF-8"

if ($AdminCidr -eq "") {
    $AdminCidr = (Invoke-RestMethod https://checkip.amazonaws.com).Trim() + "/32"
}
"Admin access (SSH) allowed from: $AdminCidr"

# Stop the script if a stack fails, so the next one never starts on a broken base
function Test-Step($name) {
    if ($LASTEXITCODE -ne 0) {
        throw "$name failed. Read the events: aws cloudformation describe-stack-events --stack-name $name"
    }
    "$(Get-Date -Format HH:mm:ss) $name done"
}

"$(Get-Date -Format HH:mm:ss) 1/6 network"
aws cloudformation deploy --template-file natverk.yaml --stack-name nordvik-natverk `
    --parameter-overrides AdminCidr=$AdminCidr --no-fail-on-empty-changeset
Test-Step "nordvik-natverk"

"$(Get-Date -Format HH:mm:ss) 2/6 IAM"
aws cloudformation deploy --template-file iam.yaml --stack-name nordvik-iam `
    --capabilities CAPABILITY_NAMED_IAM --no-fail-on-empty-changeset
Test-Step "nordvik-iam"

"$(Get-Date -Format HH:mm:ss) 3/6 data (Multi-AZ database, takes 15-20 minutes)"
aws cloudformation deploy --template-file data.yaml --stack-name nordvik-data `
    --parameter-overrides DbBackupDays=$DbBackupDays --no-fail-on-empty-changeset
Test-Step "nordvik-data"

"$(Get-Date -Format HH:mm:ss) 4/6 web"
aws cloudformation deploy --template-file webb.yaml --stack-name nordvik-webb `
    --parameter-overrides AppVersion=$AppVersion --no-fail-on-empty-changeset
Test-Step "nordvik-webb"

"$(Get-Date -Format HH:mm:ss) 5/6 monitoring"
aws cloudformation deploy --template-file overvakning.yaml --stack-name nordvik-overvakning `
    --parameter-overrides AlarmEmail=$AlarmEmail --no-fail-on-empty-changeset
Test-Step "nordvik-overvakning"

# Budgets is a global service, its CloudFormation type only exists in us-east-1
"$(Get-Date -Format HH:mm:ss) 6/6 budget"
aws cloudformation deploy --template-file budget.yaml --stack-name nordvik-budget `
    --region us-east-1 --parameter-overrides AlarmEmail=$AlarmEmail --no-fail-on-empty-changeset
Test-Step "nordvik-budget"

$url = aws cloudformation describe-stacks --stack-name nordvik-webb `
    --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text
""
"Done. The portal: $url"
"The web stack waited until both servers answered, so the portal works now."
"Confirm the email from AWS Notifications, otherwise no alarms arrive."