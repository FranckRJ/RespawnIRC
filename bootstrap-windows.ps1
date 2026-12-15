# Installe de quoi compiler RespawnIRC sous Windows sur une machine vierge : les Build Tools de
# Visual Studio, Qt 6.12.1 avec QtWebEngine, et Hunspell et zlib compilés à la main. Tout est posé
# dans la disposition attendue par les .pro, il n'y a rien à déplacer ensuite.
#
# Usage, depuis un PowerShell ordinaire, à la racine du dépôt :
#     powershell -ExecutionPolicy Bypass -File .\bootstrap-windows.ps1
#         [-QtRootDir C:\Qt] [-SkipBuildTools] [-SkipQt] [-KeepDownloads] [-Yes]
#
# Le -ExecutionPolicy Bypass est nécessaire et pas décoratif : un Windows 10 neuf est en Restricted
# et refuse le script avant de l'avoir lu. Si le dépôt vient d'une archive zip et non d'un git clone,
# il faut en plus un Unblock-File, la marque de provenance de Windows bloquant le script même ainsi.
#
# Un PowerShell ordinaire suffit : seule l'installation des Build Tools a besoin des droits
# d'administrateur, et le script élève cet installateur-là par une invite UAC plutôt que de réclamer
# d'être lancé élevé. L'invite n'apparaît que si les Build Tools manquent vraiment — sur une machine
# déjà équipée, l'étape se saute sans rien demander. Un PowerShell administrateur reste accepté, et
# ne fait alors apparaître aucune invite.
#
# Cette même installation est la seule étape à demander confirmation, pour la même raison : elle pèse
# 3,3 Go et un quart d'heure, et l'invite UAC qui la suit arrive trop vite pour qu'on ait le temps de
# lire ce qu'on autorise. -Yes s'en passe. Là encore, rien n'est demandé si les Build Tools sont déjà
# là : une reprise après un échec d'une des étapes suivantes ne redemande donc rien, et la réentrance
# du script garde toute sa valeur.
#
# Le script est réentrant : chaque étape est sautée si son résultat est déjà là, on peut donc le
# relancer après un échec sans tout retélécharger. Qt est reconnu à son qmake.exe, mais il est aussi
# réinstallé en entier quand son QtWebEngine n'est pas celui de -WebEngineVersion : c'est ainsi qu'on
# passe à une nouvelle version de QtWebEngine, qui se range sous la même 6.12.x et donc dans le même
# dossier.
#
# Compter une trentaine de minutes et environ 7 Go sur le disque, presque entièrement pour les
# Build Tools (3,3 Go) et Qt (3,8 Go une fois extrait pour 0,5 Go téléchargés, QtWebEngine compris),
# le reste étant négligeable : Hunspell et zlib pèsent 2,4 Mo de téléchargement et se compilent en
# une quinzaine de secondes.
#
# Le script s'arrête à l'installation : il affiche pour finir les commandes de build-windows.ps1, de
# run-windows.ps1 et de dist-windows.ps1, qui sont la suite de la chaîne.
#
# Ce script est en UTF-8 avec BOM, comme les trois autres .ps1 du dépôt et pour la même raison :
# PowerShell 5.1 lit un .ps1 comme de l'ANSI sans lui et tous les accents des messages sont abîmés.

[CmdletBinding()]
param(
    [string]$QtRootDir = 'C:\Qt',
    [string]$QtVersion = '6.12.1',
    [string]$QtArch = 'msvc2022_64',
    # Les modules à prendre en plus du paquet de base, qui contient déjà qtdeclarative. QtWebEngine
    # n'en fait pas partie : depuis Qt 6.8 il est dans les « Extensions », un autre arbre du dépôt.
    [string[]]$QtModules = @('qtmultimedia', 'qtpositioning', 'qtwebchannel'),
    # Depuis Qt 6.12, QtWebEngine est publié comme un produit à part, avec son propre numéro
    # (QTBUG-149519) : 61400 est la 6.140.0. Le dépôt de Qt la range sous 6120 et sous 6121, compilée
    # contre chacune : celle de 6121 (26 novembre 2026) a deux correctifs de sécurité de Chromium de
    # plus que celle de 6120. Ce sous-dossier ne se saute pas : sous 6120, le dossier de
    # l'architecture placé directement sous extensions/qtwebengine/6120 est une préversion de
    # juillet 2026, compilée contre un autre Qt6Gui, qui s'installe et se compile mais avec laquelle
    # le programme ne démarre pas (« ??0QAccessibleInterface@@QEAA@XZ » introuvable).
    [string]$WebEngineVersion = '61400',
    # Le numéro du SDK est à adapter, c'est celui qui était courant quand ces lignes ont été écrites.
    [string]$WindowsSdkComponent = 'Microsoft.VisualStudio.Component.Windows11SDK.26100',
    # 7zr.exe, pour les archives .7z de Qt : le tar de Windows ne connaît pas le LZMA. C'est la version
    # réduite de 7-Zip, qui ne lit que le .7z, le seul format du dépôt de Qt, et tient en un seul
    # fichier. Elle vient des releases GitHub de 7-Zip, vers lesquelles renvoie la page de
    # téléchargement de 7-zip.org. L'empreinte est celle que GitHub affiche pour ce fichier.
    [string]$SevenZipVersion = '26.06',
    [string]$SevenZipSha256 = 'E80DB2DAD715A6C5ADABE292D31ED54E11F4E9B99CA349827B50573B175891BC',
    [string]$HunspellVersion = '1.7.3',
    [string]$ZlibVersion = '1.3.1',
    [switch]$SkipBuildTools,
    [switch]$SkipQt,
    [switch]$KeepDownloads,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repoDir = $PSScriptRoot
$downloadDir = Join-Path $repoDir 'build\bootstrap'
$qtDir = Join-Path $QtRootDir "$QtVersion\$QtArch"

# Les mêmes que dans windows-common.ps1, recopiées pour que ce script reste autonome : il tourne avant
# que quoi que ce soit d'autre n'existe sur la machine. C'est le seul des quatre scripts Windows à
# avoir une raison de ne dépendre de rien, et cette duplication-là est délibérée.
function Import-MsvcEnvironment
{
    if(Get-Command nmake -ErrorAction SilentlyContinue)
    {
        return
    }

    # vswhere ignore les Build Tools sans -products *, ils ne sont pas considérés comme un produit.
    $vswhereBin = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"

    if(-not (Test-Path $vswhereBin))
    {
        throw "vswhere est introuvable : les Build Tools de Visual Studio ne sont pas installés."
    }

    $vsDir = & $vswhereBin -products * -latest -property installationPath

    if(-not $vsDir)
    {
        throw "Aucune installation de Visual Studio trouvée par vswhere."
    }

    $vcvarsBin = Join-Path $vsDir 'VC\Auxiliary\Build\vcvars64.bat'

    if(-not (Test-Path $vcvarsBin))
    {
        throw "$vcvarsBin est introuvable : le composant VC.Tools.x86.x64 manque à l'installation."
    }

    # vcvars64.bat pose ses variables dans son propre processus, on les récupère en lisant son `set`.
    # Il écrit au passage une ligne « 'vswhere.exe' is not recognized » sur sa sortie d'erreur, qui
    # arrive donc directement à la console : elle vient de son propre code, elle est sans effet, et
    # dist-windows.ps1 la produit à l'identique. Ne pas la faire taire avec un 2>$null, ce qui
    # masquerait aussi les vraies erreurs de vcvars.
    & cmd /c "`"$vcvarsBin`" && set" | ForEach-Object {
        if($_ -match '^([^=]+)=(.*)$')
        {
            Set-Item -Path "Env:$($matches[1])" -Value $matches[2]
        }
    }
}

# Les outils natifs écrivent leur progression sur la sortie d'erreur : avec $ErrorActionPreference à
# 'Stop', chaque ligne deviendrait une erreur fatale alors que la commande a réussi. On juge donc sur
# le code de retour, et sur lui seul.
function Invoke-BuildTool
{
    param([string]$Name, [scriptblock]$Command)

    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try
    {
        & $Command 2>&1 | ForEach-Object { "$_" } | Out-Null
    }
    finally
    {
        $ErrorActionPreference = $previousPreference
    }

    if($LASTEXITCODE -ne 0)
    {
        throw "$Name a échoué (code $LASTEXITCODE)."
    }
}

function Get-FileIfNeeded
{
    param([string]$Url, [string]$Path)

    if(Test-Path $Path)
    {
        Write-Host "   déjà téléchargé : $(Split-Path $Path -Leaf)"
        return
    }

    Write-Host "   téléchargement de $(Split-Path $Path -Leaf)..."
    Invoke-WebRequest $Url -OutFile $Path -TimeoutSec 1800
}

function Get-SevenZipBin
{
    $sevenZipBin = Join-Path $downloadDir "7zr-$SevenZipVersion.exe"
    Get-FileIfNeeded -Url "https://github.com/ip7z/7zip/releases/download/$SevenZipVersion/7zr.exe" -Path $sevenZipBin

    $hash = (Get-FileHash $sevenZipBin -Algorithm SHA256).Hash

    if($hash -ne $SevenZipSha256)
    {
        Remove-Item $sevenZipBin -Force
        throw "L'empreinte SHA-256 de 7zr.exe ne correspond pas : $hash au lieu de $SevenZipSha256. Fichier effacé, relancer le script ; si l'écart persiste, ne pas contourner la vérification sans comprendre."
    }

    return $sevenZipBin
}

# Les paquets d'un dépôt de Qt, réduits à ceux qui ont des archives à télécharger.
function Get-PackagesOfQtRepository
{
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$NameOfCache)

    $xmlPath = Join-Path $downloadDir "Updates-$NameOfCache.xml"
    Get-FileIfNeeded -Url "$BaseUrl/Updates.xml" -Path $xmlPath

    [xml]$document = Get-Content $xmlPath -Raw -Encoding UTF8

    return $document.Updates.PackageUpdate | Where-Object { $_.DownloadableArchives }
}

# Les archives d'un paquet, extraites dans $DestinationDir. download.qt.io renvoie les archives vers
# des miroirs, mais sert lui-même le .sha256 de chacune : c'est contre lui qu'elles sont vérifiées.
function Install-QtPackage
{
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)]$Packages,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$DestinationDir,
        [Parameter(Mandatory)][string]$SevenZipBin
    )

    $package = $Packages | Where-Object { $_.Name -eq $Name }

    if(-not $package)
    {
        throw "Paquet introuvable dans le dépôt de Qt : $Name. Vérifier -QtVersion et -QtArch."
    }

    Write-Host "   $Name"

    foreach($thisArchive in ($package.DownloadableArchives -split ','))
    {
        $archiveName = $thisArchive.Trim()

        if(-not $archiveName)
        {
            continue
        }

        # Le nom d'une archive est le même d'une version de Qt à l'autre : la version du paquet le
        # précède, comme dans l'URL, pour qu'un changement de version ne reprenne pas l'ancienne.
        $archiveUrl = "$BaseUrl/$($package.Name)/$($package.Version)$archiveName"
        $archivePath = Join-Path $downloadDir "$($package.Version)$archiveName"
        Get-FileIfNeeded -Url $archiveUrl -Path $archivePath

        $expectedHash = ((Invoke-WebRequest "$archiveUrl.sha256" -UseBasicParsing).Content.Trim() -split '\s+')[0]
        $hash = (Get-FileHash $archivePath -Algorithm SHA256).Hash

        if($hash -ne $expectedHash)
        {
            Remove-Item $archivePath -Force
            throw "L'empreinte SHA-256 de $archiveName ne correspond pas à celle de download.qt.io : fichier effacé, relancer le script."
        }

        Invoke-BuildTool -Name "7zr ($archiveName)" -Command {
            & $SevenZipBin x $archivePath "-o$DestinationDir" -y -bso0 -bsp0
        }
    }
}

# Ce que l'installateur de Qt fait après l'extraction : un qt.conf, pour que qmake trouve son propre
# dossier, et la licence libre dans qconfig.pri, sans quoi qmake réclame licheck.exe.
function Complete-QtInstallation
{
    $qconfigPri = Join-Path $qtDir 'mkspecs\qconfig.pri'
    (Get-Content $qconfigPri) -replace '^QT_EDITION = .*', 'QT_EDITION = OpenSource' -replace '^QT_LICHECK = .*', 'QT_LICHECK =' |
        Set-Content $qconfigPri -Encoding Ascii

    $qtConf = Join-Path $qtDir 'bin\qt.conf'

    if(-not (Test-Path $qtConf))
    {
        Set-Content $qtConf "[Paths]`r`nPrefix=.." -Encoding Ascii
    }
}

# Le numéro de dossier de la version de QtWebEngine installée dans $qtDir (61401 pour la 6.140.1),
# écrit comme -WebEngineVersion, ou $null sans QtWebEngine. Il se lit dans la DLL elle-même : ce qui a
# été installé par une version antérieure de ce script n'a laissé aucune autre trace.
function Get-InstalledWebEngineVersion
{
    $webEngineCore = Join-Path $qtDir 'bin\Qt6WebEngineCore.dll'

    if(-not (Test-Path $webEngineCore))
    {
        return $null
    }

    $version = [version](Get-Item $webEngineCore).VersionInfo.ProductVersion

    return "$($version.Major)$($version.Minor)$($version.Build)"
}

New-Item -ItemType Directory -Force -Path $downloadDir | Out-Null

# 1. Les Build Tools. Les deux composants sont nécessaires : VC.Tools.x86.x64 seul pose bien cl.exe
#    mais aucun Windows Kits, et depuis Visual Studio 2015 les en-têtes de la bibliothèque C standard
#    appartiennent au SDK et pas au compilateur — un #include <stdio.h> suffit à s'en rendre compte.
Write-Host "== 1/4 Build Tools de Visual Studio"

if($SkipBuildTools)
{
    Write-Host "   ignoré (-SkipBuildTools)"
}
elseif(Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe")
{
    Write-Host "   déjà installés"
}
else
{
    # Seule cette étape demande l'élévation : les quatre autres écrivent dans le dépôt et dans
    # $QtRootDir. On ne la réclame donc qu'ici, et pas en tête de script, pour qu'une reprise après
    # coup ou un -SkipBuildTools puisse tourner depuis un PowerShell ordinaire. C'est aussi ce qui
    # fait qu'aucune invite UAC n'apparaît sur une machine déjà équipée : le `elseif` ci-dessus a
    # rendu la main avant d'arriver ici.
    $identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin = $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    # Demander avant, et seulement ici. C'est de loin l'étape la plus lourde du script — les quatre
    # autres réunies pèsent un dixième de celle-ci — et la seule qui écrive hors du dépôt et de
    # $QtRootDir. Surtout, l'invite UAC arrive dans la seconde qui suit le Start-Process : annoncer
    # l'élévation juste avant de la demander ne laissait pas le temps de lire l'annonce, et on se
    # retrouvait à autoriser une élévation sans savoir laquelle. Les deux libellés cités sont ceux de
    # l'invite, vus à l'écran et retrouvés dans le binaire — « Visual Studio Installer » est sa
    # FileDescription, « Microsoft Corporation » le sujet de sa signature Authenticode. Ce sont ceux
    # de vs_BuildTools.exe comme du setup.exe posé par l'installation, qui est le même bootstrapper.
    # Ce bloc est dans le `else`, donc il
    # n'apparaît pas sur une machine qui a déjà les Build Tools, ni avec -SkipBuildTools : personne
    # n'a à valider une étape qui ne va rien faire.
    if(-not $Yes)
    {
        Write-Host ""
        Write-Host "   Les Build Tools de Visual Studio ne sont pas installés, et c'est l'étape la plus"
        Write-Host "   lourde : environ 3,3 Go téléchargés puis installés, une quinzaine de minutes, le"
        Write-Host "   processeur occupé tout du long, et des fichiers écrits dans Program Files."

        if($isAdmin -ne $true)
        {
            Write-Host ""
            Write-Host "   Une invite UAC va s'afficher pour cette installation, et pour elle seule. Elle"
            Write-Host "   annonce « Visual Studio Installer », éditeur vérifié « Microsoft Corporation »."
            Write-Host "   Elle arrive juste après, et doit être acceptée dans les deux minutes : passé ce"
            Write-Host "   délai Windows l'annule de lui-même et le script s'arrête."
        }

        Write-Host ""
        Write-Host "   Entrée pour continuer, Ctrl+C pour arrêter. -SkipBuildTools si MSVC est déjà là,"
        Write-Host "   -Yes pour ne plus rien demander."
        Read-Host | Out-Null
    }

    $buildToolsBin = Join-Path $downloadDir 'vs_BuildTools.exe'
    Get-FileIfNeeded -Url 'https://aka.ms/vs/17/release/vs_BuildTools.exe' -Path $buildToolsBin

    Write-Host "   installation (3,3 Go, une quinzaine de minutes, sans interface)..."

    $installArgs = @(
        '--quiet', '--wait', '--norestart',
        '--add', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        '--add', $WindowsSdkComponent
    )

    # Plutôt que d'exiger un PowerShell déjà élevé, on n'élève que l'installateur, par le -Verb RunAs
    # qui déclenche l'invite UAC. Le reste du script continue dans le processus d'origine : ce qu'il
    # écrit dans le dépôt et dans $QtRootDir appartient donc à l'utilisateur courant, et non à
    # l'administrateur comme ce serait le cas en relançant tout le script élevé.
    if($isAdmin -eq $true)
    {
        $process = Start-Process -FilePath $buildToolsBin -Wait -PassThru -ArgumentList $installArgs
    }
    else
    {
        Write-Host "   élévation nécessaire, accepter l'invite UAC qui va s'afficher..."

        try
        {
            $process = Start-Process -FilePath $buildToolsBin -Verb RunAs -Wait -PassThru -ArgumentList $installArgs
        }
        catch
        {
            # Le refus de l'invite arrive en InvalidOperationException « This command cannot be run
            # due to the error: The operation was canceled by the user. », sans exception interne :
            # le Win32Exception 1223 y est aplati en texte, il n'y a donc aucun code à tester, et le
            # message suit la langue de Windows. Ce catch attrape aussi les autres
            # échecs de lancement — annoncer un refus dans ces cas-là enverrait chercher au mauvais
            # endroit, on rapporte donc la cause telle quelle plutôt que de la deviner.
            throw "L'installateur des Build Tools n'a pas pu être lancé avec élévation : $($_.Exception.Message) S'il s'agit du refus de l'invite UAC, l'accepter ; sinon relancer depuis un PowerShell administrateur, ou passer -SkipBuildTools si MSVC est déjà là."
        }
    }

    # 3010 vaut succès, il signale seulement qu'un redémarrage est conseillé. Un code absent n'est pas
    # un échec : -Verb RunAs ne permet pas toujours de le relever sur un processus élevé. On laisse
    # alors juger l'Import-MsvcEnvironment qui suit, qui échoue de toute façon si rien n'est installé.
    if($null -ne $process.ExitCode -and $process.ExitCode -ne 0 -and $process.ExitCode -ne 3010)
    {
        throw "L'installation des Build Tools a échoué (code $($process.ExitCode))."
    }
}

# 2. Qt, pris dans le dépôt en ligne de Qt sans compte ni installateur. Pas d'aqtinstall : aucune
#    version publiée ne sait installer Qt 6.11 ou plus récent sous Windows. C'est QtWebEngine qui
#    impose MSVC, Chromium ne se compilant pas avec MinGW.
Write-Host "== 2/4 Qt $QtVersion avec QtWebEngine"

$isQtInstalled = Test-Path (Join-Path $qtDir 'bin\qmake.exe')
$installedWebEngineVersion = if($isQtInstalled) { Get-InstalledWebEngineVersion } else { $null }

if($SkipQt)
{
    Write-Host "   ignoré (-SkipQt)"
}
elseif($isQtInstalled -and $installedWebEngineVersion -eq $WebEngineVersion)
{
    Write-Host "   déjà installé dans $qtDir, avec QtWebEngine $WebEngineVersion"
}
else
{
    # Un autre QtWebEngine est installé : tout le dossier est remplacé plutôt que d'extraire le nouveau
    # par-dessus, ce qui laisserait en place les fichiers de l'ancien qu'un nouveau n'aurait plus. Ça
    # ne s'est pas vu entre 61400 et 61401, qui ont le même nombre de fichiers, mais rien ne le promet.
    if($isQtInstalled)
    {
        $installedDescription = if($installedWebEngineVersion) { "QtWebEngine $installedWebEngineVersion" } else { "aucun QtWebEngine" }
        Write-Host "   $qtDir a $installedDescription au lieu de $WebEngineVersion : effacé pour être réinstallé"
        Remove-Item -Recurse -Force $qtDir
    }

    Write-Host "   installation dans $qtDir (0,5 Go à télécharger, 3,8 Go une fois extrait)..."

    $sevenZipBin = Get-SevenZipBin
    $versionTag = $QtVersion -replace '\.', ''
    $repoUrl = 'https://download.qt.io/online/qtsdkrepository/windows_x86'

    # Depuis Qt 6.11, chaque architecture a son propre Updates.xml, et les archives commencent au
    # dossier de l'architecture : elles s'extraient donc dans $qtDir.
    $desktopUrl = "$repoUrl/desktop/qt6_$versionTag/qt6_${versionTag}_$QtArch"
    $desktopPackages = Get-PackagesOfQtRepository -BaseUrl $desktopUrl -NameOfCache "desktop-$versionTag"

    $desktopNames = @("qt.qt6.$versionTag.win64_$QtArch") + @($QtModules | ForEach-Object { "qt.qt6.$versionTag.addons.$_.win64_$QtArch" })

    foreach($thisName in $desktopNames)
    {
        Install-QtPackage -BaseUrl $desktopUrl -Packages $desktopPackages -Name $thisName -DestinationDir $qtDir -SevenZipBin $sevenZipBin
    }

    $webEngineUrl = "$repoUrl/extensions/qtwebengine/$versionTag/$WebEngineVersion/$QtArch"
    $webEnginePackages = Get-PackagesOfQtRepository -BaseUrl $webEngineUrl -NameOfCache "webengine-$versionTag-$WebEngineVersion"
    Install-QtPackage -BaseUrl $webEngineUrl -Packages $webEnginePackages -Name "extensions.qtwebengine.$versionTag.$WebEngineVersion.win64_$QtArch" `
        -DestinationDir $qtDir -SevenZipBin $sevenZipBin

    Complete-QtInstallation

    if(-not (Test-Path (Join-Path $qtDir 'bin\qmake.exe')))
    {
        throw "qmake est introuvable dans $qtDir après l'installation : vérifier -QtVersion et -QtArch."
    }
}

Import-MsvcEnvironment

# 3. Hunspell et zlib. Rien n'est fourni par le système sous Windows. Ce sont deux petites
#    bibliothèques sans dépendance : les compiler prend une quinzaine de secondes, contre une dizaine
#    de minutes et 912 Mo pour vcpkg, dont les deux tiers vont à libiconv qui ne sert à rien ici.
#    /MD est indispensable, c'est la bibliothèque C++ dynamique, celle qu'utilise Qt : avec /MT
#    l'édition de liens échouerait. On compile deux fois, release et debug : une bibliothèque release
#    seule suffisait à `nmake release`, mais faisait échouer `nmake debug` en LNK2038 sur
#    `RuntimeLibrary` et `_ITERATOR_DEBUG_LEVEL`, /MD et /MDd ne se mélangeant pas dans un même binaire.
Write-Host "== 3/4 Hunspell $HunspellVersion"

$hunspellLib = Join-Path $repoDir 'hunspell\lib\hunspell.lib'
$hunspellLibDebug = Join-Path $repoDir 'hunspell\lib\hunspelld.lib'

if((Test-Path $hunspellLib) -and (Test-Path $hunspellLibDebug))
{
    Write-Host "   déjà compilé"
}
else
{
    $archivePath = Join-Path $downloadDir "hunspell-$HunspellVersion.zip"
    Get-FileIfNeeded -Url "https://github.com/hunspell/hunspell/archive/refs/tags/v$HunspellVersion.zip" -Path $archivePath
    Expand-Archive $archivePath -DestinationPath $downloadDir -Force

    $sourceDir = Join-Path $downloadDir "hunspell-$HunspellVersion\src\hunspell"
    Write-Host "   compilation..."
    Push-Location $sourceDir

    try
    {
        # HUNSPELL_STATIC est nécessaire dès la compilation de Hunspell : sans lui son hunvisapi.h
        # déclare tout en __declspec(dllimport) et l'édition de liens échouera.
        Invoke-BuildTool -Name 'cl (hunspell)' -Command { & cl /nologo /c /O2 /MD /EHsc /DHUNSPELL_STATIC *.cxx }
        Invoke-BuildTool -Name 'lib (hunspell)' -Command { & lib /nologo /OUT:hunspell.lib *.obj }

        # Seconde passe pour hunspelld.lib. cl écrit toujours <source>.obj, il faut donc effacer les
        # objets release avant, sans quoi la seconde bibliothèque reprendrait les premiers. /Z7 plutôt
        # que /Zi : il range les symboles dans les .obj, qui les emportent dans le .lib, quand /Zi les
        # laisserait dans un vc140.pdb que personne ne copie et que l'éditeur de liens réclamerait
        # ensuite en LNK4099.
        Remove-Item *.obj -Force
        Invoke-BuildTool -Name 'cl (hunspell debug)' -Command { & cl /nologo /c /Od /MDd /Z7 /EHsc /DHUNSPELL_STATIC *.cxx }
        Invoke-BuildTool -Name 'lib (hunspell debug)' -Command { & lib /nologo /OUT:hunspelld.lib *.obj }
    }
    finally
    {
        Pop-Location
    }

    New-Item -ItemType Directory -Force -Path (Join-Path $repoDir 'hunspell\include\hunspell') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $repoDir 'hunspell\lib') | Out-Null

    foreach($thisHeader in @('hunspell.hxx', 'hunspell.h', 'hunvisapi.h', 'atypes.hxx', 'w_char.hxx'))
    {
        Copy-Item (Join-Path $sourceDir $thisHeader) (Join-Path $repoDir 'hunspell\include\hunspell') -Force
    }

    Copy-Item (Join-Path $sourceDir 'hunspell.lib'), (Join-Path $sourceDir 'hunspelld.lib') (Join-Path $repoDir 'hunspell\lib') -Force
}

# zlib se compile deux fois pour la même raison que Hunspell, mais le symptôme est plus discret :
# étant en C, il n'emporte ni _ITERATOR_DEBUG_LEVEL ni l'enregistrement RuntimeLibrary que les
# en-têtes C++ posent, donc l'éditeur de liens ne peut pas rendre de LNK2038. Il ne reste que le
# /DEFAULTLIB:MSVCRT des objets release, qui dégénère en simple avertissement LNK4098 et fait cohabiter
# deux CRT dans le même binaire. C'est précisément le genre de mélange — allouer dans l'une, libérer
# dans l'autre — que la section « Corruption de tas sous Windows » de CLAUDE.md apprend à traquer : le
# laisser dans le binaire de débogage reviendrait à y introduire le défaut qu'on l'utilise à chercher.
Write-Host "== 4/4 zlib $ZlibVersion"

$zlibLib = Join-Path $repoDir 'zlib\lib\zlib.lib'
$zlibLibDebug = Join-Path $repoDir 'zlib\lib\zlibd.lib'

if((Test-Path $zlibLib) -and (Test-Path $zlibLibDebug))
{
    Write-Host "   déjà compilé"
}
else
{
    # L'archive de la release s'appelle zlib131.zip pour la 1.3.1 : le numéro y perd ses points.
    $archiveName = "zlib$($ZlibVersion -replace '\.', '').zip"
    $archivePath = Join-Path $downloadDir $archiveName
    Get-FileIfNeeded -Url "https://github.com/madler/zlib/releases/download/v$ZlibVersion/$archiveName" -Path $archivePath
    Expand-Archive $archivePath -DestinationPath $downloadDir -Force

    $sourceDir = Join-Path $downloadDir "zlib-$ZlibVersion"
    Write-Host "   compilation..."
    Push-Location $sourceDir

    try
    {
        Invoke-BuildTool -Name 'cl (zlib)' -Command { & cl /nologo /c /O2 /MD *.c }
        # zlib.lib est le nom que zlib.pri prend déjà par défaut sous MSVC, et celui que produit aussi
        # vcpkg : le choisir ici évite un ZLIB_LIB_NAME sur chaque appel à qmake. Il n'y a rien qui
        # oblige à ce nom, la recette est libre — c'est justement pourquoi autant prendre celui-là.
        Invoke-BuildTool -Name 'lib (zlib)' -Command { & lib /nologo /OUT:zlib.lib *.obj }

        # Seconde passe, comme pour Hunspell et avec le même Remove-Item pour la même raison.
        Remove-Item *.obj -Force
        Invoke-BuildTool -Name 'cl (zlib debug)' -Command { & cl /nologo /c /Od /MDd /Z7 *.c }
        Invoke-BuildTool -Name 'lib (zlib debug)' -Command { & lib /nologo /OUT:zlibd.lib *.obj }
    }
    finally
    {
        Pop-Location
    }

    New-Item -ItemType Directory -Force -Path (Join-Path $repoDir 'zlib\include') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $repoDir 'zlib\lib') | Out-Null
    Copy-Item (Join-Path $sourceDir 'zlib.h'), (Join-Path $sourceDir 'zconf.h') (Join-Path $repoDir 'zlib\include') -Force
    Copy-Item (Join-Path $sourceDir 'zlib.lib'), (Join-Path $sourceDir 'zlibd.lib') (Join-Path $repoDir 'zlib\lib') -Force
}

if($KeepDownloads -eq $false)
{
    Remove-Item $downloadDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "== Terminé. Vérification de ce qui est en place :"

$checks = [ordered]@{
    'qmake'          = Join-Path $qtDir 'bin\qmake.exe'
    'windeployqt'    = Join-Path $qtDir 'bin\windeployqt.exe'
    'hunspell.lib'   = $hunspellLib
    'hunspelld.lib'  = $hunspellLibDebug
    'zlib.lib'       = $zlibLib
    'zlibd.lib'      = $zlibLibDebug
}

$missing = 0

foreach($thisCheck in $checks.GetEnumerator())
{
    if(Test-Path $thisCheck.Value)
    {
        Write-Host ("   ok      {0}" -f $thisCheck.Key)
    }
    else
    {
        Write-Host ("   MANQUE  {0} ({1})" -f $thisCheck.Key, $thisCheck.Value)
        $missing++
    }
}

if($missing -gt 0)
{
    throw "$missing élément(s) manquant(s) : relancer le script, il reprendra où il en était."
}

# Les trois commandes reprennent le -ExecutionPolicy Bypass de celle qui a lancé ce script, et ce
# n'est pas de la ceinture et bretelles : la machine qui vient d'être amorcée est justement celle où
# la stratégie d'exécution n'a pas été touchée, donc un `.\build-windows.ps1` nu y est refusé par un
# PSSecurityException — constaté, en suivant les lignes affichées ici. Ne pas essayer de n'afficher la
# forme longue que si elle est nécessaire : `Get-ExecutionPolicy` répond `Bypass` dans ce processus,
# qui a justement été lancé ainsi, et la variable PSExecutionPolicyPreference le transmet aux enfants.
# Le test conclurait donc « inutile » précisément sur les machines qui en ont besoin.
Write-Host ""
Write-Host "Les commandes ci-dessous reprennent le -ExecutionPolicy Bypass de celle qui a lancé ce"
Write-Host "script : sans lui, un Windows dont la stratégie d'exécution est restée au défaut refuse"
Write-Host "le .ps1 avant même de le lire."

# Le -QtDir n'est plus affiché quand Qt est là où les trois scripts vont le chercher tout seuls, et
# c'est le cas ordinaire puisque c'est ce script qui vient de l'y poser. Il l'était auparavant
# toujours, ce qui donnait des commandes justes mais faisait croire l'argument obligatoire : un
# .\dist-windows.ps1 tapé sans lui échouait alors sur « Qt introuvable », au sortir d'un amorçage qui
# venait pourtant d'installer Qt. Il reste affiché pour un -QtRootDir hors du défaut, où il est
# vraiment nécessaire. Le C:\Qt écrit ici est celui que windows-common.ps1 fouille : c'est une
# duplication, de la même espèce et pour la même raison que celle des deux fonctions plus haut — ce
# script ne charge rien du dépôt, puisqu'il tourne avant que la machine soit équipée.
if($qtDir -like 'C:\Qt\*')
{
    $qtDirArg = ''
    Write-Host ""
    Write-Host "Qt étant dans $qtDir, les trois scripts le trouvent seuls : il n'y a pas de -QtDir à"
    Write-Host "leur passer."
}
else
{
    $qtDirArg = " -QtDir $qtDir"
}

Write-Host ""
Write-Host "Pour compiler, avec ses tests :"
Write-Host "    powershell -ExecutionPolicy Bypass -File .\build-windows.ps1$qtDirArg -Tests"
Write-Host ""
Write-Host "Pour compiler et essayer le programme :"
Write-Host "    powershell -ExecutionPolicy Bypass -File .\run-windows.ps1$qtDirArg"
Write-Host ""
Write-Host "Pour fabriquer l'archive distribuable :"
Write-Host "    powershell -ExecutionPolicy Bypass -File .\dist-windows.ps1$qtDirArg"
