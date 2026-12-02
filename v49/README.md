# AWS Uppgift 8 (v49): Examination, Nordvik Fastigheter AB

**Namn:** Idris Altun

**Kurs:** AWS, MOV25

**Datum:** 2026-12-02

**Repo:** https://github.com/80idralt/aws/tree/master/v49

## Sammanfattning

Nordvik Fastigheter AB vill ha en hyresgästportal i WordPress på AWS. Portalen ska klara toppen vid månadsskiftet, fortsätta svara om en server eller en hel zon faller bort och vara säker. Den ska byggas som kod och övervakas centralt. Driften får kosta högst 120 USD i månaden och all data ska ligga i Sverige.

Jag började med att läsa verksamhetsunderlaget och räkna på siffrorna. Utifrån dem tog jag åtta beslut innan jag skrev någon kod. Sedan byggde jag miljön som sex CloudFormation-stackar: nätverk, IAM, data, webb, övervakning och budget. Allt byggs med ett kommando (`deploy.ps1`) och rivs med ett (`destroy.ps1`).

Portalen körs på 2 till 6 servrar i två zoner bakom en lastbalanserare. Databasen är en Multi-AZ-databas i RDS och de uppladdade filerna ligger på EFS. Backup av både databasen och filerna läggs i S3 varje natt och sparas i 30 dagar. Fyra IAM-roller styr vem som får göra vad. IT-drift och konsulten kliver in i sina roller med MFA. Servrarna och en Lambda har egna roller utan nycklar. Sex larm skickar mejl till driften.

Jag har testat allt på riktigt. En server dog och ersattes av sig själv. Databasen bytte zon på 28 sekunder. Under last växte gruppen från 2 till 6 servrar och krympte igen. En ny version rullades ut utan avbrott. Ett raderat inlägg och en raderad fil kom tillbaka från backupen. Hela miljön revs och byggdes upp från noll på 25 minuter. Till sist byggde jag den från en ren klon av det här repot, precis som en främling skulle göra.

Allt ligger i regionen eu-north-1 i Stockholm. Driften beräknas kosta 107.65 USD i månaden. Alla resurser heter `nordvik-` följt av syftet, till exempel `nordvik-vpc`, `nordvik-web`, `nordvik-db` och `nordvik-alb`. Backup-bucketen heter `nordvik-backup-80idralt-01`, eftersom S3-namn måste vara unika i hela AWS.

![Arkitektur](images/arkitektur.svg)

## Innehåll

1. [Underlaget och mina beslut](#underlaget-och-mina-beslut)
2. [Del A: Tjänsterna jag använder](#del-a-tjänsterna-jag-använder)
3. [Del A: VM, containers och serverless](#del-a-vm-containers-och-serverless)
4. [Del A: Varför central monitorering är viktig för Nordvik](#del-a-varför-central-monitorering-är-viktig-för-nordvik)
5. [Delmoment 1: Compute](#delmoment-1-compute)
6. [Delmoment 2: IAM](#delmoment-2-iam)
7. [Delmoment 3: Nätverk och säkerhet](#delmoment-3-nätverk-och-säkerhet)
8. [Delmoment 4: Storage och databas](#delmoment-4-storage-och-databas)
9. [Delmoment 5: IaC](#delmoment-5-iac)
10. [Delmoment 6: Skalbarhet och tillgänglighet](#delmoment-6-skalbarhet-och-tillgänglighet)
11. [Delmoment 7: Central monitorering](#delmoment-7-central-monitorering)
12. [Delmoment 8: Cloud native](#delmoment-8-cloud-native)
13. [Defense in depth i hela lösningen](#defense-in-depth-i-hela-lösningen)
14. [Det här sker automatiskt](#det-här-sker-automatiskt)
15. [All data i Sverige](#all-data-i-sverige)
16. [Kostnad](#kostnad)
17. [Avgränsningar](#avgränsningar)
18. [Fel jag hittade och rättade](#fel-jag-hittade-och-rättade)
19. [Så återskapar du miljön](#så-återskapar-du-miljön)
20. [Filer](#filer)

## Underlaget och mina beslut

Uppgiften säger att valen ska utgå från verksamhetsunderlaget. Därför räknade jag först.

En t3.micro klarar ungefär 30 samtidiga besökare innan CPU går över 70 procent. Vid månadsskiftet kommer upp mot 120 besökare. Det blir 120 delat med 30, alltså 4 servrar precis vid 70 procent. Men larmet ska gå vid 70 procent i 5 minuter. Om servrarna ligger där hela toppen tjuter larmet hela tiden. Därför siktar skalningen på 50 procent. Då klarar en server ungefär 21 besökare och 120 besökare kräver 6 servrar.

Dagtid är det bara 10 till 20 besökare och en server skulle räcka. På natten är det nästan inga. Men portalen ska tåla att en server eller en zon faller bort. Därför står det alltid minst en server i varje zon, även på natten.

Toppen på 120 besökare kommer inte bara vid månadsskiftet. Den kan också komma vid en större driftstörning, när många hyresgäster loggar in samtidigt för att anmäla fel. Den toppen går inte att planera. Därför räcker inte bara ett schema, CPU-målet måste också kunna skala ut på egen hand.

Datan är liten men växer. Databasen är 2 GB och växer med 100 MB i månaden. Om fem år är den ungefär 8 GB, så 20 GB disk räcker länge. De uppladdade filerna är 20 GB och växer med 500 MB i månaden. EFS växer av sig själv och kostar bara för det som används. Backupen ska sparas i 30 dagar utanför servrarna.

| Beslut | Mitt val | Varför |
|---|---|---|
| 1. Servrar | t3.micro, minst 2, högst 6, CPU-mål 50 %, minst 4 från den 25:e till den 2:a | En per zon för robusthet. 6 räcker för 120 besökare. Månadsskiftet är känt i förväg så servrarna står redo. Driftstörningar fångas av CPU-målet. |
| 2. Databas | RDS MariaDB Multi-AZ | Med en databas i en zon går portalen ner om zonen faller. Multi-AZ byter zon av sig själv. |
| 3. Backup | Databasdump och nya filer till S3 varje natt, versioning, 30 dagar | Uppgiften kräver backup av både databas och filer utanför servrarna. Bara ändrade filer skickas, så det blir billigt. |
| 4. IAM | Fyra roller: drift, konsult, webbservrar och sajtkoll | Personer får rättigheter först när de kliver in i rollen med MFA. Servrarna har inga nycklar. |
| 5. Nätverk | Servrarna i publika subnät utan NAT Gateway, SSH bara från AdminCidr | NAT kostar 35 till 40 USD per zon och månad. Servrarna går ändå inte att nå utifrån. |
| 6. Kod | Sex stackar, ett skript bygger och ett river | Delar som lever olika länge ligger i olika stackar. |
| 7. Övervakning | Larmen från uppgiften plus tre egna, loggar i 30 dagar, budget 120 USD | Exakt de gränser Nordvik angav. De extra larmen fångar fel som CPU inte visar. |
| 8. Cloud native | Lambda för sajtkollen nu, WordPress i Fargate som nästa steg | Nordvik vill lägga mindre tid på serverunderhåll. |

## Del A: Tjänsterna jag använder

### Compute

EC2 är virtuella servrar som jag hyr och betalar för så länge de är igång. Portalens webbservrar är EC2 av typen t3.micro med Amazon Linux 2023. En launch template är ritningen för en ny server. Den säger vilken avbild, storlek, security group och roll servern får och vilket skript den kör när den startar (user data). Därför blir varje ny server likadan utan att någon loggar in.

Auto Scaling startar servrar efter ritningen och håller antalet mellan min och max. Den ersätter en server som slutar svara och lägger till servrar när CPU stiger. Application Load Balancer (ALB) är portalens enda adress mot internet. Den skickar varje besökare till en frisk server och kollar var 15:e sekund att servrarna svarar.

Lambda kör kod utan server. Jag använder den för en sajtkoll som öppnar portalen var 5:e minut.

### Network

En region är ett område med flera datacenter, här Stockholm (eu-north-1). Varje Availability Zone är ett eller flera egna datacenter med egen el och eget nät. Därför sprider jag allt viktigt över två zoner. Om den ena faller finns den andra kvar.

VPC är Nordviks eget nät i AWS. Det är uppdelat i fyra subnät, ett publikt och ett privat i varje zon. Ett subnät blir publikt genom sin route table, som skickar trafik ut genom en Internet Gateway. De privata subnäten har bara en lokal route och når aldrig internet.

Security groups är brandväggar runt varje resurs. De kommer ihåg samtal, så svaret får alltid gå tillbaka. Jag har byggt dem som en kedja där varje grupp bara släpper in den förra. NACL är en brandvägg vid subnätets dörr. Den minns inga samtal, så svarstrafiken behöver egna regler. Den är det andra lagret om en security group skulle bli fel.

### Storage

RDS är en hanterad databas. AWS sköter servern under den, patchar och tar backup. Med Multi-AZ finns en kopia i den andra zonen som tar över av sig själv. EFS är en nätverksdisk som alla servrar delar. Där ligger WordPress uppladdade filer, så att alla servrar ser samma bilder och en ny server ser allt direkt. S3 är objektlagring. Där ligger backupen. EBS är servrarnas egen krypterade disk på 8 GB, där bara operativsystem och WordPress kärna ligger. Inget på den behöver sparas.

## Del A: VM, containers och serverless

En virtuell maskin är en hel dator i mjukvara med eget operativsystem. Det är det Nordvik har nu med EC2. Jag bestämmer allt, men jag ansvarar också för allt. Operativsystemet måste uppdateras och agenten skötas. En ny server tar några minuter att starta.

En container packar bara programmet och det det behöver. Flera containers delar på samma operativsystem. De startar på sekunder och blir likadana överallt. Med ECS på Fargate sköter AWS även maskinerna under containrarna, så det finns inget operativsystem för Nordvik att patcha.

Serverless betyder att det inte finns någon server att tänka på alls. Koden körs när något händer och kostar bara när den körs. Lambda-sajtkollen kör 8 640 gånger i månaden och hamnar inom gratisnivån.

Ju längre upp man går desto mindre underhåll blir det, men också mindre kontroll. WordPress är byggt för att köra hela tiden på en webbserver med en disk. Det passar en VM eller en container, men inte Lambda utan att bygga om sajten.

## Del A: Varför central monitorering är viktig för Nordvik

I Nordviks miljö finns inte en fast server att titta på. Auto Scaling startar och tar bort servrar hela tiden. Under mitt lasttest fanns det sex servrar en kvart och sedan fyra. Om loggarna bara låg på servrarna hade de försvunnit med dem. Därför skickar varje server sina loggar och mätvärden till CloudWatch från första minuten. Där finns de kvar i 30 dagar även när servern är borta.

CPU räcker inte. En server kan ha låg CPU men fullt minne eller full disk och ändå sluta fungera. Därför mäter agenten minne och disk. AWS ser inte dem själv. CPU styr också skalningen, så den måste mätas för hela gruppen.

Larmen gör att någon får veta innan hyresgästerna ringer. Gränserna kommer från Nordvik: CPU över 70 procent i 5 minuter, minne över 80 och disk över 80. Jag har lagt till tre larm som fångar sådant CPU inte visar: en server som inte svarar, att portalen inte svarar utifrån och att nattens backup inte blev av. En backup som tyst slutat fungera märks annars först när man behöver den.

Övervakningen hjälper också kostnaden. Budgeten varnar innan 120 USD är nådd och dashboarden visar om gruppen har fler servrar än den behöver.

## Delmoment 1: Compute

Värdmiljön är en launch template (`nordvik-web-lt`) och en Auto Scaling-grupp (`nordvik-web-asg`). Den senaste Amazon Linux 2023 slås upp när stacken byggs, så ingen gammal avbild används. Servrarna kräver IMDSv2, vilket skyddar rollens nycklar på servern. Serverns disk är krypterad, eftersom `wp-config.php` med databasens lösenord ligger där.

WordPress version är låst med parametern `WordPressVersion`. En server som startar om tre månader får samma version som de andra. WordPress får inte heller uppdatera sig självt. Det skulle bara uppdatera den server som råkar köra uppdateringen. Då skulle servrarna bli olika. En ny version av WordPress rullas i stället ut som allt annat, en server i taget. En server är alltså färdig när den har startat. Den ändrar inte sig själv efteråt, utan byts ut mot en ny.

User data-skriptet bygger varje server på samma sätt. Det installerar Apache och PHP och startar CloudWatch-agenten först, så att jag får data även om något senare steg går fel. Sedan hämtar det databasens användare och lösenord ur Secrets Manager, skriver `wp-config.php` och monterar EFS. Lösenordet hålls utanför loggen med `set +x`.

Den första servern installerar WordPress med WP-CLI. Ingen behöver klicka i installationen. Den ser att den är först genom en mapp på EFS: `mkdir` lyckas för exakt en server, även om två startar samma sekund. Samma server skapar en fil med inloggningsnycklar på EFS. Alla servrar använder den, annars skulle en hyresgäst bli utloggad när lastbalanseraren skickar hen till en annan server.

Sist skriver servern `version.txt` och skickar en signal till CloudFormation när WordPress svarar 200. Stacken blir inte klar förrän båda servrarna har signalerat.

Med best practice menar jag det här. Ingen server konfigureras för hand och ingen server är viktigare än någon annan. All data som ska finnas kvar ligger utanför servern, i RDS och EFS. Lösenord ligger i Secrets Manager och inte i koden. Servern använder en roll i stället för nycklar. Anslutningen till databasen är krypterad. Sajtens adress och inloggningsnycklarna är samma på alla servrar. Varje server rapporterar själv att den fungerar innan den tar emot besökare. WordPress driftsätts som det är, jag har bara gjort inställningar i `wp-config.php`.

```bash
# Tell CloudFormation that this server works, but only when
# WordPress answers 200 here. No signal = the change is rolled back.
for i in $(seq 1 30); do
  if curl -sf -o /dev/null http://localhost/wp-login.php; then
    break
  fi
  sleep 10
done
curl -sf -o /dev/null http://localhost/wp-login.php
/opt/aws/bin/cfn-signal -e 0 --region ${AWS::Region} \
  --stack ${AWS::StackName} --resource WebGroup
```

Verifiering efter bygget:

```text
PS> aws ec2 describe-instances `
      --filters Name=tag:Name,Values=nordvik-web Name=instance-state-name,Values=running `
      --query "Reservations[].Instances[].[InstanceId,InstanceType,Placement.AvailabilityZone,MetadataOptions.HttpTokens]" `
      --output table
|  i-02af2885cbde99f4a|  t3.micro |  eu-north-1a |  required |
|  i-05ab1eb9189cee0b9|  t3.micro |  eu-north-1b |  required |

PS> curl.exe -s -o NUL -w "Start page: %{http_code}`n" $url
Start page: 200
PS> (curl.exe -s $url | Select-String -Pattern "<title>.*</title>").Matches.Value
<title>Nordvik hyresgastportal</title>
```

Titeln kommer från user data. Den visar att WordPress installerades automatiskt.

## Delmoment 2: IAM

Uppgiften säger att IT-drift administrerar hela miljön och att konsulten bara får läsa. Det låter som att least privilege inte går för IT-drift. Jag löste det genom att skilja på vem man är och vad man får göra just nu.

Användarna `nordvik-drift-1`, `-2` och `-3` ligger i gruppen `nordvik-drift`. Gruppen ger inga rättigheter alls utom en: att kliva in i rollen `nordvik-drift-role`. Rollen kräver MFA och gäller högst en timme. Varje gång någon kliver in syns det i CloudTrail. Ett stulet lösenord räcker alltså inte och ingen har adminrätt hela tiden.

Rollen har AdministratorAccess men också en regel som nekar allt utanför eu-north-1. All data ska ligga i Sverige. Nu kan inte ens IT-drift råka skapa något i en annan region. Globala tjänster som IAM och budget är undantagna. Mitt eget byggkonto omfattas inte, eftersom regeln bara gäller rollen. Här är ett utdrag. Hela regeln finns i `iam.yaml`:

```yaml
- Effect: Deny
  NotAction:
    - iam:*
    - sts:*
    - budgets:*
    ...
  Resource: "*"
  Condition:
    StringNotEquals:
      aws:RequestedRegion: eu-north-1
```

Konsulten fungerar på samma sätt med `nordvik-konsult-role`. Jag valde bort AWS färdiga ReadOnlyAccess. Den låter också läsa filer i S3, alltså backupen med hela databasen. Konsulten ska bara se instanser, larm och loggar. Därför fick rollen AmazonEC2ReadOnlyAccess, CloudWatchReadOnlyAccess och CloudWatchLogsReadOnlyAccess.

Servrarna har `nordvik-web-role`. Den får läsa de två hemligheterna och läsa och skriva i backup-bucketen. Den får aldrig radera. Lambdan har `nordvik-sajtkoll-role`, som bara får skicka mätvärden till sitt eget namespace. Inga användare har nycklar eller lösenord i koden. De skapas när en riktig person börjar.

### Så samverkar rollerna

Rollerna hänger ihop i kedjor. En IT-tekniker loggar in som sin användare, som inte får göra något. Med MFA kliver hen in i `nordvik-drift-role` och får tillfälliga nycklar i en timme. Med dem kan hen till exempel köra `deploy.ps1`. CloudFormation bygger då servrar som får `nordvik-web-role` genom en instance profile. Servern använder sin roll för att hämta databasens lösenord, skicka mätvärden och lägga backup i S3. Lambdan använder sin egen roll för att skicka sajtkollens mätvärden. Ingen del har mer än den behöver och ingenstans finns en nyckel som kan läcka.

I konsolen kliver IT-drift in i rollen med Switch role. I terminalen ser det ut så här. Kontonumret hämtas i första raden, så det behöver inte stå i repot. Koden efter `--token-code` är den som MFA-appen visar just då:

```powershell
$acc = aws sts get-caller-identity --query Account --output text
aws sts assume-role --role-arn "arn:aws:iam::${acc}:role/nordvik-drift-role" `
    --role-session-name nordvik-drift-1 `
    --serial-number "arn:aws:iam::${acc}:mfa/nordvik-drift-1" --token-code 123456
```

### Verifiering

Jag verifierade med IAM:s policysimulator. Utskrifterna är förkortade till själva resultatet:

```text
--- IT-drift user without the role: no rights ---
|  ec2:TerminateInstances |  implicitDeny  |
|  sts:AssumeRole         |  implicitDeny  |
--- IT-drift user -> drift role ---
|  sts:AssumeRole |  allowed  |
--- IT-drift user -> konsult role ---
|  sts:AssumeRole |  implicitDeny  |
--- Drift role in Sweden: can administer ---
|  ec2:RunInstances     |  allowed  |
|  rds:DeleteDBInstance |  allowed  |
--- Drift role in Ireland: denied ---
|  ec2:RunInstances     |  explicitDeny  |
|  rds:CreateDBInstance |  explicitDeny  |
--- Konsult role: read yes, change and backups no ---
|  ec2:DescribeInstances     |  allowed       |
|  cloudwatch:DescribeAlarms |  allowed       |
|  logs:FilterLogEvents      |  allowed       |
|  ec2:TerminateInstances    |  implicitDeny  |
|  s3:GetObject              |  implicitDeny  |
--- Web role: backup read and write yes, delete no ---
|  s3:PutObject    |  allowed       |
|  s3:GetObject    |  allowed       |
|  s3:DeleteObject |  implicitDeny  |
--- Site check role: own namespace yes ---
|  cloudwatch:PutMetricData |  allowed  |
--- Site check role: other namespace no ---
|  cloudwatch:PutMetricData |  implicitDeny  |
--- MFA required to step into the roles ---
{ "Bool": { "aws:MultiFactorAuthPresent": "true" } }
--- No access keys on any Nordvik user ---
nordvik-drift-1 keys: 0
nordvik-drift-2 keys: 0
nordvik-drift-3 keys: 0
nordvik-konsult-1 keys: 0
```

Den första kontrollen frågade om användaren får kliva in i vilken roll som helst. Svaret är nej, eftersom gruppen bara får kliva in i en enda roll. Ordet explicitDeny för Irland visar att Sverige-regeln slår ut AdministratorAccess. Ett uttryckligt nej vinner alltid i IAM.

## Delmoment 3: Nätverk och säkerhet

Nätverket har fem lager. Om ett lager blir fel stoppar nästa.

1. Route tables. De privata subnäten har ingen väg till internet.
2. NACL. Det publika subnätet släpper in 80 och 443 från alla, SSH bara från AdminCidr och svarstrafik. Det privata subnätet släpper bara in 3306 och 2049 från de publika subnäten.
3. Security groups i kedja. Internet når `alb-sg`. `web-sg` släpper bara in port 80 från `alb-sg`. `db-sg` och `efs-sg` släpper bara in `web-sg`.
4. RDS är inte publik och S3 blockerar all publik åtkomst.
5. Kryptering. Databasen kräver TLS. RDS, EFS, S3 och servrarnas diskar är krypterade.

Webbservrarna står i publika subnät utan NAT Gateway. En NAT Gateway hade kostat 35 till 40 USD per zon och månad, alltså 70 till 80 för två zoner. Det ryms inte i 120 USD tillsammans med en Multi-AZ-databas. Servrarna har en publik adress, eftersom de behöver nå internet när de startar. De installerar paket, hämtar WordPress och pratar med AWS-tjänster som Secrets Manager, S3 och CloudWatch. Utan en väg ut kan en ny server inte bygga sig själv. Ingen kan däremot nå servrarna direkt utifrån. Det visade jag från min egen dator:

```text
--- 1. Portal through the load balancer ---
HTTP 200
--- 2. Web server directly on port 80 ---
False
--- 3. SSH from the admin address ---
True
--- 4. Database from the internet ---
Database name points to: 10.0.2.221
False
--- 5. Backup bucket without login ---
HTTP 403
```

Jag valde bort en bastion. Den hade varit en server till att betala och patcha. Det går emot Nordviks önskan om mindre serverunderhåll. Servrarna är engångsvaror som byts ut, så SSH behövs bara vid felsökning.

### Admin-regeln vid driftsättning

`AdminCidr` är en parameter i `natverk.yaml`. Den styr både SSH-regeln i `web-sg` och regel 120 i NACL:en. Under arbetet är den min egen IP. Vid driftsättning körs samma kommando med kontorsnätet. Ingen fil ändras. Jag testade bytet:

```text
PS> aws cloudformation deploy --template-file natverk.yaml --stack-name nordvik-natverk `
      --parameter-overrides AdminCidr="198.51.100.0/24"
Successfully created/updated stack - nordvik-natverk
--- Security group, SSH rule ---
198.51.100.0/24
--- NACL, SSH rule ---
198.51.100.0/24
--- SSH from my computer now ---
False
--- The portal still works ---
HTTP 200
```

Sedan bytte jag tillbaka till min IP för att kunna fortsätta arbeta.

## Delmoment 4: Storage och databas

Databasen är RDS MariaDB i Multi-AZ, krypterad och inte publik. Lösenordet skapas av Secrets Manager. CloudFormation läser det direkt ur hemligheten när databasen skapas. Ingen människa ser det och det står aldrig i någon fil.

```yaml
MasterUsername: !Sub "{{resolve:secretsmanager:${DbSecret}:SecretString:username}}"
MasterUserPassword: !Sub "{{resolve:secretsmanager:${DbSecret}:SecretString:password}}"
```

```text
PS> aws rds describe-db-instances --db-instance-identifier nordvik-db `
      --query "DBInstances[0].{Status:DBInstanceStatus,Engine:Engine,Version:EngineVersion,
      Class:DBInstanceClass,MultiAZ:MultiAZ,Zone:AvailabilityZone,StandbyZone:SecondaryAvailabilityZone,
      Public:PubliclyAccessible,Encrypted:StorageEncrypted,BackupDays:BackupRetentionPeriod}" `
      --output table
|  BackupDays  |  1            |
|  Class       |  db.t3.micro  |
|  Encrypted   |  True         |
|  Engine      |  mariadb      |
|  MultiAZ     |  True         |
|  Public      |  False        |
|  StandbyZone |  eu-north-1a  |
|  Status      |  available    |
|  Version     |  11.8.9       |
|  Zone        |  eu-north-1b  |
```

Den aktiva databasen stod i 1b och reserven i 1a. MariaDB 11.8 kräver krypterad anslutning, därför har WordPress inställningen `MYSQL_CLIENT_FLAGS` och backupen `--ssl`. Varför BackupDays är 1 står under Avgränsningar.

Databasen har 20 GB disk. Med Nordviks tillväxt på 100 MB i månaden räcker den i många år. Disken går att göra större utan avbrott om det behövs. EFS har ingen fast storlek. Den växer med de 500 MB filer som tillkommer varje månad och kostar bara för det som ligger där.

De uppladdade filerna ligger på EFS. Filer som inte rörts på 30 dagar flyttas till en billigare lagringsklass. Jag laddade upp en bild via en server och den fanns på båda:

```text
--- i-02af2885cbde99f4a in eu-north-1a ---
Skarmbild-2026-11-30-111257-1024x749.png
127.0.0.1:/     8.0E     0  8.0E   0% /var/www/html/wp-content
--- i-05ab1eb9189cee0b9 in eu-north-1b ---
Skarmbild-2026-11-30-111257-1024x749.png
127.0.0.1:/     8.0E     0  8.0E   0% /var/www/html/wp-content
```

8.0E betyder 8 exabyte, alltså EFS och inte serverns disk. 127.0.0.1 betyder att EFS monteras krypterat via en lokal tunnel.

### Backup

Varje natt klockan 02.30 UTC, alltså 03.30 svensk vintertid, kör alla servrar backupskriptet. Bara den server som först tar dagens lås på EFS gör jobbet. Den dumpar databasen över en krypterad anslutning och lägger den i S3 med datum i namnet. Sedan synkar den de uppladdade filerna. Bara nya och ändrade filer skickas, så efter första natten är det några MB i stället för 20 GB. Till sist skickar den mätvärdet BackupOK till CloudWatch.

Bucketen har versioning. Om en fil skrivs över finns den gamla versionen kvar. Servern får inte radera, så inte ens en hackad server kan förstöra backupen. Livscykelregler sköter de 30 dagarna. En databasdump göms efter 30 dagar och finns sedan kvar som gammal version i 30 dagar till innan den tas bort. Det gäller också en fil som skrivits över.

```text
--- Backup on i-02af2885cbde99f4a ---
2026-11-30 backup done
--- Backup on i-05ab1eb9189cee0b9 ---
2026-11-30 another server runs the backup today

PS> aws s3 ls s3://nordvik-backup-80idralt-01 --recursive --human-readable
2026-11-30 11:21:00  133.4 KiB db/2026-11-30.sql.gz
2026-11-30 11:21:01  797.5 KiB files/uploads/2026/11/Skarmbild-2026-11-30-111257-1024x749.png
...

PS> aws s3api get-bucket-lifecycle-configuration --bucket nordvik-backup-80idralt-01 `
      --query "Rules[].{Id:ID,Filter:Filter}" --output json
[
    { "Id": "db-dumps-30-days",     "Filter": { "Prefix": "db/" } },
    { "Id": "old-versions-30-days", "Filter": { "Prefix": "" } }
]
```

Backupen gick att se i S3. Så här återställs den om databasen eller filerna skulle förstöras. Kommandona körs på en av webbservrarna, som redan har rätt att läsa backupen. De gör samma sak som backupskriptet fast åt andra hållet.

```bash
# The day to go back to
DAY=2026-12-01

# Database: fetch the dump and load it into RDS over TLS.
# The server role may read the secret, the address is taken from wp-config.php.
export AWS_DEFAULT_REGION=eu-north-1
SECRET_JSON=$(aws secretsmanager get-secret-value --secret-id nordvik-db-secret \
  --query SecretString --output text)
DB_USER=$(echo "$SECRET_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["username"])')
export MYSQL_PWD=$(echo "$SECRET_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["password"])')
DB_HOST=$(sudo grep DB_HOST /var/www/html/wp-config.php | cut -d"'" -f4)
aws s3 cp s3://nordvik-backup-80idralt-01/db/$DAY.sql.gz - | gunzip \
  | mysql --ssl -h "$DB_HOST" -u "$DB_USER" wordpress

# Files: copy the uploaded files back to EFS
sudo aws s3 sync s3://nordvik-backup-80idralt-01/files/uploads \
  /var/www/html/wp-content/uploads --region eu-north-1
sudo chown -R apache:apache /var/www/html/wp-content/uploads
```

Jag provade återställningen som en brandövning. Först skapade jag ett inlägg och en fil i uploads, med svenska tecken i båda. Sedan körde jag backupskriptet för hand. Därefter raderade jag inlägget och filen. Till sist återställde jag med exakt de kommandon som står ovan:

```text
--- 1. Something to lose ---
| 5  | Vattnet stängs av fredag 5/12 |
| 1  | Hello world!                  |
Hyresavi december, förfallodag 30/12

--- 2. Backup by hand ---
$ sudo /usr/local/bin/nordvik-backup.sh
2026-12-01 backup done
2026-12-01 13:50:51   20.2 KiB db/2026-12-01.sql.gz
2026-12-01 13:50:51   38 Bytes files/uploads/2026/12/hyresavi-december.txt

--- 3. The disaster ---
$ sudo wp post delete $POST_ID --force --path=/var/www/html --allow-root
Success: Deleted post 5.
$ sudo rm /var/www/html/wp-content/uploads/2026/12/hyresavi-december.txt
| 1  | Hello world! |
File: HTTP 404

--- 4. After the restore ---
| 5  | Vattnet stängs av fredag 5/12 |
| 1  | Hello world!                  |
Hyresavi december, förfallodag 30/12
```

Inlägget kom tillbaka med samma nummer, alltså är det samma rad från dumpen och inte ett nytt inlägg. De svenska tecknen överlevde både dumpen och återläsningen. Det är viktigt för en svensk hyresvärd. En sak att veta är att en återställd dump skriver över allt som har ändrats i databasen sedan backupen togs.

![Portalen efter återställningen](images/portal-efter-aterstallning.png)

Om en fil har skrivits över finns den gamla versionen kvar i 30 dagar. Den hittas med `aws s3api list-object-versions`.

## Delmoment 5: IaC

Hela lösningen är CloudFormation i sex filer. Delar som lever olika länge ligger i olika stackar. Nätverket ändras nästan aldrig, webbservrarna byts hela tiden och databasen får aldrig följa med av misstag när webben ändras.

| Stack | Fil | Innehåll |
|---|---|---|
| nordvik-natverk | natverk.yaml | VPC, subnät, routing, NACL, security groups |
| nordvik-iam | iam.yaml | Grupper, användare, fyra roller |
| nordvik-data | data.yaml | Hemligheter, RDS, EFS, backup-bucket |
| nordvik-webb | webb.yaml | Lastbalanserare, launch template, Auto Scaling, loggar, agentens inställningar |
| nordvik-overvakning | overvakning.yaml | Larm, mejl, dashboard, sajtkoll |
| nordvik-budget | budget.yaml | Budget 120 USD (i us-east-1) |

Stackarna hämtar det de behöver från varandra med exporter. Inget id skrivs för hand. Parametrar gör att samma kod fungerar under arbetet och i drift: `AdminCidr`, `AlarmEmail`, `DbBackupDays`, `AppVersion`, `WordPressVersion` och `BudgetLimit`.

`deploy.ps1` bygger allt i rätt ordning och stoppar om en stack misslyckas. En inställning som inte anges behåller det värde stacken redan har. En vanlig körning kan alltså inte råka ta tillbaka version 1, sätta backupen till 1 dag eller byta kontorsnätet mot den egna IP-adressen. `destroy.ps1` river i omvänd ordning och tömmer backup-bucketen först, eftersom en bucket med versioning måste vara tom. Jag rev hela miljön och byggde den från noll:

```text
PS> .\destroy.ps1
12:23:55 deleting nordvik-budget
...
12:29:05 emptying nordvik-backup-80idralt-01
12:29:08 6 versions deleted
...
12:34:46 nordvik-natverk deleted

PS> .\deploy.ps1 -AlarmEmail $epost
12:36:28 1/6 network
12:37:35 nordvik-natverk done
12:40:43 nordvik-iam done
12:54:23 nordvik-data done
12:59:01 nordvik-webb done
13:00:38 nordvik-overvakning done
13:01:15 nordvik-budget done
Done. The portal: http://nordvik-alb-1652345484.eu-north-1.elb.amazonaws.com
```

Från tomt konto till fungerande portal tog det 25 minuter utan ett enda steg i konsolen.

Koden är versionshanterad i det här repot. Jag byggde en stack i taget och gav varje del en egen commit. Rättningarna efter testerna har också egna commits, så att det går att se när något ändrades och varför. Så här började historiken:

```text
PS> git log --oneline -- v49
d608209 v49: dokumentation av Nordviks portal
0530138 v49: arkitekturskiss, dashboard och kostnadskalkyl
d38936d v49: skript som bygger och river hela miljön
5238f03 v49: larm, dashboard, sajtkoll och budget på 120 USD
01516fa v49: webbservrar med Auto Scaling, nattlig backup och utrullning
861f16a v49: Multi-AZ-databas, EFS och backup-bucket med versioning
983c5a6 v49: IAM med fyra roller, MFA och Sverige-lås för IT-drift
062820e v49: nätverk för Nordvik med NACL och security groups i kedja
```

## Delmoment 6: Skalbarhet och tillgänglighet

Gruppen har 2 till 6 servrar över två zoner. Skalningen siktar på 50 procent CPU. Ett schema höjer minimum till 4 den 25:e klockan 06 och sänker det till 2 den 3:e, eftersom Nordvik vet när toppen kommer. En topp vid en driftstörning kommer utan förvarning. Den tar CPU-målet hand om. Det är det jag testade med lasttestet nedan. På natten står de två servrarna kvar, en per zon, så att portalen tål ett bortfall även då.

```text
PS> aws autoscaling describe-scheduled-actions --auto-scaling-group-name nordvik-web-asg `
      --query "ScheduledUpdateGroupActions[].{When:Recurrence,TimeZone:TimeZone,Min:MinSize}" --output table
|  2  |  Europe/Stockholm  |  0 0 3 * *   |
|  4  |  Europe/Stockholm  |  0 6 25 * *  |
```

Tiderna i testerna nedan kommer från två håll. Mina egna rader är i svensk tid. Händelser från AWS, som Auto Scaling, RDS och CloudFormation, är i UTC och ligger en timme efter.

### En server faller

Jag stängde av en server mitt i trafiken och frågade portalen varannan sekund:

```text
Terminating i-02af2885cbde99f4a at 11:26:17
11:26:21 ERROR 502
11:26:23 ERROR 502
11:26:35 ERROR 000
11:26:42 ERROR 000
Result over 2 minutes: 56 OK, 4 errors
```

Felen kom under ungefär 25 sekunder. Lastbalanseraren märker en död server först efter två missade hälsokontroller på 15 sekunder. Efter det gick allt till den andra servern. Auto Scaling startade en ersättare i samma zon inom en minut:

```text
10:27:13  Terminating EC2 instance: i-02af2885cbde99f4a
          ... in response to an EC2 health check indicating it has been terminated or stopped.
10:27:15  Launching a new EC2 instance: i-0e2ca08b7fd0a83bc
          ... in response to an unhealthy instance needing to be replaced.
```

### En zon faller

Det går inte att stänga av en zon hos AWS. Men jag kan göra det som händer med databasen när zonen faller, en tvingad failover:

```text
PS> aws rds reboot-db-instance --db-instance-identifier nordvik-db --force-failover
Before: eu-north-1b  eu-north-1a
11:32:05 ERROR 000
11:32:07 ERROR 500
11:32:09 ERROR 500
Result over 4 minutes: 117 OK, 3 errors
After:  available  eu-north-1a  eu-north-1b

10:31:59  Multi-AZ instance failover started.
10:32:27  Multi-AZ instance failover completed
```

Databasen bytte zon på 28 sekunder och portalen märkte det i fyra sekunder. Servrarna, EFS och lastbalanseraren finns redan i båda zonerna. Hela kedjan tål alltså att en zon försvinner.

### Månadsskiftet

Jag lät båda servrarna jobba med full CPU i 15 minuter, som en topp. Auto Scaling svarade så här:

```text
10:49:51  Launching ... changing the desired capacity from 2 to 4.
10:55:57  Launching ... changing the desired capacity from 4 to 6.
11:11:23  Terminating ... changing the desired capacity from 6 to 5.
11:16:23  Terminating ... changing the desired capacity from 5 to 4.
```

Gruppen nådde taket 6, precis det jag räknat fram för 120 besökare. CPU-larmet gick 11:51 svensk tid och blev OK igen 11:57 när lasten var fördelad. Efter lasten togs servrarna bort en i taget. Portalen svarade hela tiden.

Under lasten. CPU har passerat 70 procent, CPU-larmet är rött och gruppen har gått från 2 till 4 servrar:

![Dashboard under lasttestet](images/dashboard-under-lasttest.png)

Efter lasten. Alla sex larm är gröna och hela förloppet syns, CPU upp och ner och servrarna 2, 4, 6 och sedan färre:

![Dashboard efter lasttestet](images/dashboard-efter-lasttest.png)

### Ny version utan avbrott

En ny version rullas ut med samma skript, till exempel `.\deploy.ps1 -AlarmEmail $epost -AppVersion 2`. En ny WordPress-version rullas ut på samma sätt när `WordPressVersion` ändras i `webb.yaml`. Om utrullningen sker vid månadsskiftet behåller gruppen sina 4 servrar som schemat har satt. Servrarna byts en i taget och nästa byts först när den nya har signalerat att WordPress svarar. Kommer ingen signal rullar CloudFormation tillbaka allt.

Jag körde testet i två PowerShell-fönster samtidigt. I det första körde jag `deploy.ps1` med `-AppVersion 2`. I det andra frågade en slinga portalen efter `version.txt` varannan sekund i 20 minuter. Den skrev en rad varje gång en ny server eller version svarade. Den skrev också en rad för varje fel:

```powershell
$url = aws cloudformation describe-stacks --stack-name nordvik-webb `
    --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text
$seen = @{}; $ok = 0; $fel = 0; $stop = (Get-Date).AddMinutes(20)
while ((Get-Date) -lt $stop) {
  $answer = curl.exe -s --max-time 5 "$url/version.txt"
  if ($LASTEXITCODE -ne 0 -or -not $answer) {
    $fel++; "$(Get-Date -Format HH:mm:ss) ERROR"
  } else {
    $ok++
    if (-not $seen.ContainsKey($answer)) {
      $seen[$answer] = $true
      "$(Get-Date -Format HH:mm:ss) new: $answer"
    }
  }
  Start-Sleep 2
}
"Result: $ok OK, $fel errors"
```

Det här skrev slingan under bytet:

```text
13:07:28 new: v1 i-018b14c19cd0b54c7 eu-north-1a
13:07:32 new: v1 i-05872dffadc2b841c eu-north-1b
13:09:55 new: v2 i-08c65507263882181 eu-north-1a
13:11:24 new: v2 i-066218d4b665a8af2 eu-north-1b
```

Inga fel. CloudFormation visar att den väntade på varje server:

```text
12:08:17  Rolling update initiated. Terminating 2 obsolete instance(s) in batches of 1,
          while keeping at least 1 instance(s) in service.
12:08:49  New instance(s) added to autoscaling group - Waiting on 1 resource signal(s)
12:09:50  Received SUCCESS signal with UniqueId i-08c65507263882181
12:10:06  New instance(s) added to autoscaling group - Waiting on 1 resource signal(s)
12:11:07  Received SUCCESS signal with UniqueId i-066218d4b665a8af2
12:11:07  UPDATE_COMPLETE
```

## Delmoment 7: Central monitorering

CloudWatch-agenten skickar minne och disk för varje server och för hela gruppen. Den skickar också Apaches loggar och backupens logg. Agentens inställningar ligger i Parameter Store, så varje ny server hämtar samma inställningar. Loggrupperna skapas innan första servern startar och sparas i 30 dagar.

| Larm | Mätvärde | Gräns |
|---|---|---|
| nordvik-cpu | CPU, snitt i gruppen | över 70 % i 5 minuter |
| nordvik-minne | Minne, sämsta servern | över 80 % |
| nordvik-disk | Disk, sämsta servern | över 80 % |
| nordvik-unhealthy | Server som inte svarar lastbalanseraren | 3 minuter i rad |
| nordvik-sajtkoll | Portalen svarar inte utifrån | 2 kontroller i rad |
| nordvik-backup | Ingen lyckad backup | 25 timmar |

Minne och disk larmar på den sämsta servern, eftersom en enda server med fullt minne kan krascha. Varje larm har en åtgärd i beskrivningen, så den som får mejlet vet vad hen ska göra. Larmen mejlar både när något går fel och när det är över.

Alla larm går till SNS-ämnet `nordvik-larm`. Mottagaren är parametern `AlarmEmail`. Under arbetet är det min egen e-post. Vid driftsättning körs `deploy.ps1` med Nordviks driftmejl. Adressen skrivs aldrig i koden, den anges när skriptet körs. Mottagaren måste bekräfta mejlet från AWS en gång.

```text
--- Email subscription confirmed ---
|  Confirmed | Protocol   |
|  True      |  email     |

--- The agent sends memory and disk ---
PS> aws cloudwatch list-metrics --namespace CWAgent --recently-active PT3H `
      --query "Metrics[].[MetricName,length(Dimensions)]" --output table
|  disk_used_percent  |  1 |
|  mem_used_percent   |  2 |
|  disk_used_percent  |  5 |
|  mem_used_percent   |  2 |
|  mem_used_percent   |  1 |
|  disk_used_percent  |  5 |

--- Logs from every server, collected in one place ---
PS> aws logs describe-log-streams --log-group-name /nordvik/httpd/access --query "logStreams[].logStreamName" --output table
|  i-02af2885cbde99f4a  |
|  i-05ab1eb9189cee0b9  |
```

En dimension betyder hela gruppen. Det är den larmen tittar på. Två dimensioner är minnet per server och fem är disken per server.

```text
PS> aws cloudwatch describe-alarms --alarm-name-prefix nordvik- `
      --query "MetricAlarms[].[AlarmName,MetricName,Statistic,Period,EvaluationPeriods,ComparisonOperator,Threshold]" `
      --output table
|  nordvik-backup   |  BackupOK           |  Sum     |  3600 |  25 |  LessThanThreshold              |  1.0  |
|  nordvik-cpu      |  CPUUtilization     |  Average |  300  |  1  |  GreaterThanThreshold           |  70.0 |
|  nordvik-disk     |  disk_used_percent  |  Maximum |  300  |  1  |  GreaterThanThreshold           |  80.0 |
|  nordvik-minne    |  mem_used_percent   |  Maximum |  300  |  1  |  GreaterThanThreshold           |  80.0 |
|  nordvik-sajtkoll |  Available          |  Minimum |  300  |  2  |  LessThanThreshold              |  1.0  |
|  nordvik-unhealthy|  UnHealthyHostCount |  Maximum |  60   |  3  |  GreaterThanOrEqualToThreshold  |  1.0  |
```

Ett av mejlen från testerna:

```text
ALARM: "nordvik-backup" in EU (Stockholm)
State Change: INSUFFICIENT_DATA -> ALARM
Reason: Threshold Crossed: no datapoints were received for 25 periods and 25 missing
datapoints were treated as [Breaching].
Description: No successful backup in 25 hours. Action: read the log group /nordvik/backup
and run the backup by hand.
```

Larmet gick innan den första backupen var körd. Efter backupen kom ett OK-mejl. Backupens logg låg samtidigt i CloudWatch, även för servern som avstod för att en annan redan körde.

Budgeten `nordvik-budget` på 120 USD mejlar vid 80 och 100 procent av den verkliga kostnaden. Den mejlar också när AWS räknar med att månaden går över 100 procent. Den varningen är viktigast, eftersom den kommer innan pengarna är slut.

```text
PS> $acc = aws sts get-caller-identity --query Account --output text
PS> aws budgets describe-notifications-for-budget --account-id $acc --budget-name nordvik-budget `
      --region us-east-1 --query "Notifications[].[NotificationType,Threshold]" --output table
|  ACTUAL         |  100.0     |
|  ACTUAL         |  80.0      |
|  FORECASTED     |  100.0     |

PS> aws budgets describe-budget --account-id $acc --budget-name nordvik-budget --region us-east-1 `
      --query "Budget.{Limit:BudgetLimit.Amount,Spent:CalculatedSpend.ActualSpend.Amount,Forecast:CalculatedSpend.ForecastedSpend.Amount}" `
      --output json
{ "Limit": "120.0", "Spent": "0.0", "Forecast": "4.882" }
```

Utskriften är från den 1 december. AWS hade inte räknat in dagens timmar än. Prognosen är låg eftersom miljön mest har varit riven. Står miljön uppe hela månaden närmar den sig kalkylens 107.65.

## Delmoment 8: Cloud native

Nordvik vill på sikt lägga mindre tid på serverunderhåll. Min strategi utgår från det.

Steg 0 är redan gjort. Allt utom webbservrarna är hanterade tjänster: RDS, EFS, S3, ALB, Auto Scaling och Secrets Manager. Nordvik äger ingen databasserver eller backuphårdvara.

Steg 1 är också gjort. Småjobb körs serverless. Sajtkollen är en Lambda som EventBridge startar var 5:e minut. Den kräver ingen server och kostar i praktiken inget.

```text
PS> aws lambda invoke --function-name nordvik-sajtkoll --cli-binary-format raw-in-base64-out sajtkoll-svar.json
200
PS> Get-Content sajtkoll-svar.json
{"available": 1, "response_ms": 280}
PS> aws events describe-rule --name nordvik-sajtkoll-schema --query "{Schedule:ScheduleExpression,State:State}" --output table
|  rate(5 minutes) |  ENABLED  |
```

Steg 2 är det jag rekommenderar härnäst. WordPress flyttas till containers i ECS på Fargate. Avbilden ligger i ECR. Samma lastbalanserare, databas och EFS används. Då finns inget operativsystem för IT-drift att patcha och en ny version är en ny container som startar på sekunder i stället för minuter. Flytten berör bara webblagret, resten av lösningen står kvar. Det gör risken liten.

Det blir också säkrare. Det finns ingen SSH in till containrarna, så port 22 och nyckeln försvinner helt. Varje container får en egen roll, precis som servrarna har i dag. Avbilden byggs en gång och är likadan överallt, så ingen server kan ha glidit iväg från de andra.

Nackdelen är priset. I Pricing Calculator för Stockholm kostar två Fargate-tasks med 0.5 vCPU och 1 GB minne dygnet runt ungefär 40 USD i månaden. Två t3.micro kostar ungefär 17 USD. Mellanskillnaden på drygt 20 USD i månaden motsvarar mindre än en timmes arbete för IT-drift. Den tiden läggs i dag på att patcha och felsöka servrar, så jag bedömer att flytten lönar sig. Men med dagens upplägg hamnar driften på ungefär 130 USD, alltså över taket på 120. Därför är steg 2 något Nordvik behöver besluta om, med en större budget eller med räkningen för sparad arbetstid som underlag. Det är också skälet till att jag byggde portalen på EC2 nu.

Steg 3 är på sikt. Händelsestyrda jobb, till exempel att en Lambda förminskar bilder när de laddas upp till S3.

Jag valde bort att köra hela WordPress i Lambda. Det kräver att sajten byggs om. Uppgiften säger att WordPress ska driftsättas som den är.

## Defense in depth i hela lösningen

Defense in depth betyder att ett enda misstag inte räcker för att något ska gå förlorat. Jag har inte bara gjort det i nätverket, utan i varje del.

| Del | Lagren | Vad det skyddar mot |
|---|---|---|
| Nätverk | Route tables, NACL, security groups i kedja | Att någon når servrar eller databas direkt från internet |
| Admin-åtkomst | SSH bara från AdminCidr i både NACL och security group, nyckel i Parameter Store | Inloggningsförsök från resten av internet |
| Identitet | Användare utan egna rättigheter, roller med MFA, en timme i taget, Sverige-lås | Ett stulet lösenord, en admin som har rättigheter i onödan |
| Servrar | Roll i stället för nycklar, IMDSv2, inga lösenord i koden, krypterad disk, låst WordPress-version | Att nycklar eller lösenord läcker från en server, att servrarna glider isär |
| Databas | Privat subnät, ej publik, bara `web-sg`, TLS, krypterad disk, Multi-AZ | Avlyssning, åtkomst utifrån, att en zon faller |
| Backup | Versioning, ingen rätt att radera, bara HTTPS, blockerad publik åtkomst, 30 dagar | Att en hackad server eller ett misstag förstör backupen |
| Drift | Larm, central loggning, budget | Att ett fel eller en kostnad går obemärkt förbi |

Jag testade de flesta lagren från utsidan och med policysimulatorn. Resultaten står under delmoment 2 och 3.

## Det här sker automatiskt

Uppgiften ber om att en väsentlig del av lösningen automatiseras. Nästan inget i driften görs för hand:

| Vad | Hur | Utan automatisering hade man |
|---|---|---|
| Hela miljön | `deploy.ps1` och `destroy.ps1` | klickat i konsolen i timmar |
| WordPress-installationen | WP-CLI, admin-lösenordet slumpas i Secrets Manager | fyllt i installationssidan efter varje ombyggnad |
| Nya servrar | User data, samma för alla | loggat in och konfigurerat varje server |
| Databasens lösenord | Slumpas av AWS, läses direkt av databasen och servrarna | skrivit in och delat ut lösenordet för hand |
| Skalning | CPU-mål 50 procent och schema för månadsskiftet | startat servrar för hand den 25:e |
| Ersättning av trasiga servrar | Auto Scaling med hälsokoll | upptäckt och bytt servern själv |
| Backup | Cron varje natt med lås på EFS | kommit ihåg att ta backup |
| Ny version | Rullande byte med signaler och automatisk återställning | bytt servrar för hand och hoppats |
| Larm | Mejl när något går fel och när det är över | suttit och tittat på grafer |
| Sajtkoll | Lambda var 5:e minut | fått veta när hyresgästerna ringer |

## All data i Sverige

Alla stackar utom budgeten byggs i eu-north-1, som är Stockholm. Där ligger servrarna, databasen med sin reserv, EFS, backupen, loggarna, mätvärdena, hemligheterna och Lambdan. Inget kopieras till en annan region.

```text
PS> aws s3api get-bucket-location --bucket nordvik-backup-80idralt-01
{ "LocationConstraint": "eu-north-1" }
```

IAM och Budgets är globala tjänster. De innehåller behörigheter och ett kostnadstak, men ingen av Nordviks data. IT-drifts roll nekar dessutom allt utanför eu-north-1, så ingen kan av misstag skapa en databas eller en bucket i en annan region.

## Kostnad

Jag räknade i AWS Pricing Calculator med region Stockholm och On-Demand-priser. Kalkylen har två grupper. Normal drift är det som alltid är igång. Månadsskiftet är de två extra servrarna som schemat startar från den 25:e till den 2:a, alltså 8 dagar eller 192 timmar.

Kalkylen: https://calculator.aws/#/estimate?id=b73c8002cecfdd434cbd0dc86a2296b1190514de

Hela kalkylen som PDF: [kostnadskalkyl.pdf](kostnadskalkyl.pdf)

| Del | Antagande | USD per månad |
|---|---|---|
| RDS MariaDB | db.t3.micro, Multi-AZ, gp3 20 GB | 29.62 |
| Lastbalanserare | 1 Application Load Balancer | 18.67 |
| EC2 | 2 st t3.micro dygnet runt, 8 GB gp3 var | 17.11 |
| Publika IPv4-adresser | 4 st, två servrar och lastbalanserarens två | 14.60 |
| Trafik ut | 156 GB, 2 600 besök om dagen gånger 2 MB | 14.04 |
| CloudWatch | 10 mätvärden, 6 larm, 1 GB loggar, 1 dashboard | 4.14 |
| EFS | 20 GB | 1.67 |
| Secrets Manager | 2 hemligheter | 0.80 |
| S3 | 25 GB backup | 0.58 |
| Lambda | 8 640 körningar | 0.00 |
| **Normal drift** | | **101.23** |
| EC2 vid månadsskiftet | 2 extra servrar i 192 timmar | 4.50 |
| IPv4 vid månadsskiftet | 2 adresser i 192 timmar | 1.92 |
| **Månadsskiftet** | | **6.42** |
| **Totalt** | | **107.65** |

Det blir 107.65 USD i månaden och ryms under taket på 120. Marginalen är 12 USD.

De tre dyraste delarna är databasen, lastbalanseraren och servrarna. Databasen kostar dubbelt så mycket med Multi-AZ, ungefär 15 USD mer än en databas i en zon. Det är priset för att portalen ska överleva att en zon faller, som uppgiften kräver. Publika adresser och trafik ut kostar tillsammans nästan lika mycket som databasen. Det är värt att veta om portalen växer.

Kalkylen visar också varför jag valde bort NAT Gateway. Två NAT Gateways hade lagt till 70 till 80 USD och gjort det dyrare än 120. Om lasten skulle nå max 6 servrar en hel vecka blir det runt 6 USD till. Det ryms också.

Gratisnivån är inte medräknad. De första 100 GB trafik ut och Lambda-körningarna är gratis, så den verkliga kostnaden blir lite lägre. Moms ingår inte. RDS backup i 30 dagar i drift kostar inget extra så länge backupen är mindre än databasens disk.

## Avgränsningar

- Kontot är på AWS gratisplan, som bara tillåter 1 dags automatisk backup i RDS. Den första deployen föll på det. `DbBackupDays` är därför 1 under arbetet och 30 i drift. Kravet på 30 dagar uppfylls ändå av den nattliga dumpen i S3.
- Budgetens CloudFormation-typ finns bara i us-east-1, eftersom Budgets är en global tjänst. Den har en egen stack där. Budgeten innehåller ingen av Nordviks data, så all data ligger fortfarande i Sverige.
- Ingen HTTPS mot besökarna. Det kräver en egen domän och ett certifikat. Port 443 är förberedd i `alb-sg` och NACL:en.
- Ingen NAT Gateway och ingen bastion, av kostnadsskäl. Se delmoment 3.
- Användarna har inga lösenord, nycklar eller MFA-enheter i koden. Det är hemligheter som skapas när en riktig person börjar.
- Databasen, EFS och backup-bucketen tas bort när stacken rivs, eftersom jag rev miljön varje dag. I drift ska databasen ha `DeletionPolicy: Snapshot` och bucketen `Retain`, så att data överlever en rivning.
- Lasttestet gjordes med full CPU på servrarna och inte med riktiga besökare.
- En zon går inte att stänga av hos AWS. Zonbortfallet visade jag med en tvingad failover av databasen och med att en server i en zon ersattes.
- Backupen tar med de uppladdade filerna, som är det uppgiften kallar filer. Teman och tillägg på EFS följer inte med. De kommer från WordPress eget paket och installeras om.
- CloudTrail används med sin standardhistorik på 90 dagar. Jag har inte byggt en egen trail som sparar loggarna längre.
- Databasens version är inte låst. En ny miljö får den MariaDB-version som AWS har som standard just då. I drift bör `EngineVersion` sättas.
- EFS kräver inte krypterad anslutning. Servrarna monterar alltid krypterat, men en regel på själva disken som nekar okrypterade anslutningar vore ett lager till.

## Fel jag hittade och rättade

Uppladdningen av den första bilden misslyckades med "The uploaded file could not be moved to wp-content/uploads/2026/11". WP-CLI installerade WordPress som root och skapade då månadsmappen. Skriptet gav filerna till Apache före installationen, så mappen blev kvar som root. Jag flyttade `chown` till efter installationen och rättade ägaren på EFS med SSH:

```text
drwxr-xr-x. 2 root root 6144 Nov 30 09:48 /var/www/html/wp-content/uploads/2026/11
drwxr-xr-x. 2 apache apache 6144 Nov 30 09:48 /var/www/html/wp-content/uploads/2026/11
```

Vid granskningen av skriptet hittade jag att den andra servern kunde avbrytas av `set -e` medan den väntade på att den första installerade WordPress. Frågan ligger nu i en `if`, där ett nej inte stoppar skriptet. Jag lade också till att loggrupperna skapas innan gruppen, annars kan agenten hinna skapa en grupp först och stacken krascha.

Backupens logg i CloudWatch blev full av förloppsrader från `aws s3`. Jag lade till `--no-progress`.

När jag gick igenom koden igen hittade jag ett fel i livscykelreglerna. För mappen `db/` gällde båda reglerna. Då vinner den kortaste tiden. Gamla versioner av databasdumparna sparades bara en dag i stället för 30. Normalt märks det inte, eftersom varje dump har dagens datum i namnet och aldrig skrivs över. Men om någon skrev över dumparna skulle originalen försvinna efter en dag. Jag ändrade `NoncurrentDays` till 30 i `data.yaml` och körde `deploy.ps1` igen. Bara data-stacken ändrades.

Sist läste jag all kod en gång till och frågade "vad händer om ...?" i stället för "fungerar det?". Då hittade jag fyra fel som inget test hade visat:

- Serverns disk var inte krypterad. Kontot krypterar inte nya diskar av sig självt. Där ligger databasens lösenord i `wp-config.php`. Launch template kräver nu krypterad disk.
- Servrarna kunde få olika WordPress-versioner. Varje ny server hämtade den senaste versionen. WordPress uppdaterade dessutom sig självt på bara en server. Nu är versionen låst och självuppdateringen avstängd.
- `deploy.ps1` skickade alltid alla inställningar. En vanlig körning utan `-AppVersion 2` hade rullat tillbaka servrarna till version 1. Samma sak gällde backupdagarna och kontorsnätet. Nu skickas bara det som anges.
- En utrullning vid månadsskiftet hade satt Min tillbaka till 2 mitt i toppen. `IgnoreUnmodifiedGroupSizeProperties` behåller nu storleken från schemat.

Jag byggde miljön från noll med rättningarna och testade alla fyra. Månadsskiftet skapade jag genom att sätta Min till 4 för hand före utrullningen:

```text
--- Disks and WordPress version ---
|  i-01b810bedde9837f0 |  8 |  gp3 |  True  |
|  i-0f9765830d737de99 |  8 |  gp3 |  True  |
ver=7.1.5

--- Normal run after version 2, no settings given ---
PS> .\deploy.ps1 -AlarmEmail $epost
Admin access (SSH): keeps the address the network already has
No changes to deploy. Stack nordvik-webb is up to date
v2 i-04afeaf368b172893 eu-north-1b
v2 i-097ec6f4c2978e18b eu-north-1a

--- Min 4 by hand, then version 3 rolled out ---
PS> aws autoscaling update-auto-scaling-group --auto-scaling-group-name nordvik-web-asg --min-size 4
PS> .\deploy.ps1 -AlarmEmail $epost -AppVersion 3
|    Desired   |   Min    |
|  4           |  4       |
```

Alla sex stackar svarade "No changes" i den vanliga körningen och version 2 stod kvar. Efter version 3 var Min fortfarande 4.

## Så återskapar du miljön

Du behöver AWS CLI version 2, PowerShell 7 och ett konto med rätt att skapa allt i stackarna, till exempel IT-drifts roll. Logga in med `aws login` och använd regionen eu-north-1. Om PowerShell vägrar köra skript, kör först `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

1. Klona repot och gå till skripten:

   ```powershell
   git clone https://github.com/80idralt/aws.git
   cd aws\v49\scripts
   ```

2. Bygg allt. Skriptet frågar inte efter något mer än e-posten. Första gången används din egen IP om `-AdminCidr` inte anges. Senare körningar behåller den adress som redan gäller.

   ```powershell
   $epost = Read-Host "E-post for larm"
   .\deploy.ps1 -AlarmEmail $epost
   ```

3. Bekräfta mejlet från AWS Notifications. Annars kommer inga larm fram.

4. Öppna adressen som skriptet skriver ut. Lösenordet till WordPress admin finns i Secrets Manager:

   ```powershell
   aws secretsmanager get-secret-value --secret-id nordvik-wpadmin-secret --query SecretString --output text
   ```

5. Vid driftsättning hos Nordvik körs samma skript med kontorsnätet, driftmejlet och 30 dagars backup:

   ```powershell
   .\deploy.ps1 -AlarmEmail drift@nordvik.se -AdminCidr 198.51.100.0/24 -DbBackupDays 30
   ```

6. En ny version rullas ut med ett nytt nummer:

   ```powershell
   .\deploy.ps1 -AlarmEmail $epost -AppVersion 2
   ```

7. Riv allt:

   ```powershell
   .\destroy.ps1
   ```

SSH-nyckeln `nordvik-key` skapas av stacken och ligger krypterad i Parameter Store. Den hämtas bara vid felsökning:

```powershell
$kid = aws ec2 describe-key-pairs --key-names nordvik-key --query "KeyPairs[0].KeyPairId" --output text
aws ssm get-parameter --name "/ec2/keypair/$kid" --with-decryption --query Parameter.Value --output text
```

### Provat från en ren klon

Till sist följde jag stegen ovan i en ny mapp, med en färsk klon från GitHub. Då visste jag att repot räcker och att inget bara låg kvar på min dator. Klonen hade samma commit som mitt lokala repo.

Mitt i bygget stängde jag VS Code av misstag. Skriptet dog, men CloudFormation fortsatte bygga databasen i AWS. Jag väntade tills den var klar och körde `deploy.ps1` igen. Färdiga stackar gav "No changes" och skriptet fortsatte där det slutade:

```text
PS> aws cloudformation wait stack-create-complete --stack-name nordvik-data
PS> .\deploy.ps1 -AlarmEmail $epost
No changes to deploy. Stack nordvik-iam is up to date
No changes to deploy. Stack nordvik-data is up to date
08:47:35 4/6 web
...
08:54:28 nordvik-budget done
Done. The portal: http://nordvik-alb-1618277459.eu-north-1.elb.amazonaws.com
HTTP 200
v1 i-0b94b75ef43fd0262 eu-north-1a
v1 i-0002366edc196dfac eu-north-1b
```

Jag loggade också in i WordPress admin med lösenordet från Secrets Manager. Det fungerade. Versionen är den låsta 7.1.5:

![WordPress admin efter bygget från klonen](images/wp-admin-fran-klon.png)

## Filer

| Fil | Vad den gör |
|---|---|
| [scripts/natverk.yaml](scripts/natverk.yaml) | Nätverket och brandväggarna |
| [scripts/iam.yaml](scripts/iam.yaml) | Grupper, användare och de fyra rollerna |
| [scripts/data.yaml](scripts/data.yaml) | Hemligheter, databas, EFS och backup-bucket |
| [scripts/webb.yaml](scripts/webb.yaml) | Lastbalanserare, servrar, Auto Scaling, loggar och backupskriptet |
| [scripts/overvakning.yaml](scripts/overvakning.yaml) | Larm, mejl, dashboard och sajtkoll |
| [scripts/budget.yaml](scripts/budget.yaml) | Budgeten på 120 USD |
| [scripts/deploy.ps1](scripts/deploy.ps1) | Bygger allt |
| [scripts/destroy.ps1](scripts/destroy.ps1) | River allt |
| [images/arkitektur.svg](images/arkitektur.svg) | Arkitekturskissen |
| [images/dashboard-under-lasttest.png](images/dashboard-under-lasttest.png) | Dashboarden när CPU-larmet gick |
| [images/dashboard-efter-lasttest.png](images/dashboard-efter-lasttest.png) | Dashboarden efter lasttestet |
| [images/portal-efter-aterstallning.png](images/portal-efter-aterstallning.png) | Portalen efter återställningen från backupen |
| [images/wp-admin-fran-klon.png](images/wp-admin-fran-klon.png) | WordPress admin efter bygget från en ren klon |
| [kostnadskalkyl.pdf](kostnadskalkyl.pdf) | Kostnadskalkylen från AWS Pricing Calculator |
