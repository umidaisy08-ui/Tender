# =====================================================================
#  Сборщик тендеров на разработку ПСД (проектно-сметной документации)
#  со всех открытых тендерных площадок Узбекистана.
#
#  Запуск:  powershell -ExecutionPolicy Bypass -File .\collect.ps1
#  Результат: data.js рядом со скриптом (его читает index.html)
#
#  Площадки:
#   1. shaffofxarid.uz  (бывш. tender.mc.uz) — строительные и проектные лоты Минстроя
#   2. etender.uzex.uz  — Электронный тендер и «Eng yaxshi takliflarni tanlash» (УзРТСБ)
#   3. xt-xarid.uz      — Hayot Birja: тендеры и отборы корпоративных заказчиков
#   4. xarid.uzex.uz    — «Taklif so'rovi» (запрос предложений, УзРТСБ)
#  Скрипт только ЧИТАЕТ открытые публичные данные, ничего не отправляет.
# =====================================================================
#  Режим ПК в Узбекистане:  collect.ps1 -PushToGitHub
#   Площадки xt-xarid.uz и xarid.uzex.uz не отвечают серверам GitHub (США),
#   поэтому ПК собирает их сам и отправляет в репозиторий файл regional.json.
#   Облачный сборщик берёт оттуда данные для площадок, которые ему недоступны.
param([int]$Parallel = 12, [switch]$PushToGitHub, [string]$Repo = 'umidaisy08-ui/Tender')

$ErrorActionPreference = 'Stop'
# Журнал последнего запуска (удобно проверять автообновление)
try { Start-Transcript -Path (Join-Path $PSScriptRoot 'update.log') -Force | Out-Null } catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Net.Http
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromSeconds(90)
$http.DefaultRequestHeaders.Add('User-Agent', 'Mozilla/5.0 (PSD-Tenders-UZ collector)')
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Read-Body($bytes) { ($utf8.GetString($bytes)) | ConvertFrom-Json }
function Get-Json([string]$url) { Read-Body ($http.GetByteArrayAsync($url).GetAwaiter().GetResult()) }
function Send-Json([string]$url, $obj) {
    $content = New-Object System.Net.Http.StringContent(($obj | ConvertTo-Json -Compress -Depth 6), $utf8, 'application/json')
    $resp = $http.PostAsync($url, $content).GetAwaiter().GetResult()
    Read-Body ($resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult())
}
# Параллельная загрузка многих GET-адресов (пачками по $Parallel)
function Get-JsonMany([string[]]$urls) {
    $res = @{}
    for ($i = 0; $i -lt $urls.Count; $i += $Parallel) {
        $chunk = $urls[$i..([Math]::Min($i + $Parallel, $urls.Count) - 1)]
        $tasks = @{}
        foreach ($u in $chunk) { $tasks[$u] = $http.GetByteArrayAsync($u) }
        foreach ($u in $chunk) {
            try { $res[$u] = Read-Body ($tasks[$u].GetAwaiter().GetResult()) } catch { Write-Warning "Не загрузилось: $u" }
        }
        Write-Host -NoNewline "."
    }
    Write-Host ""
    $res
}
function S($v) { if ($null -eq $v) { '' } else { ([string]$v).Trim() } }

# --- Правила отбора ---------------------------------------------------
# Явные признаки ПСД в названии лота
$psdName = '(лойи[ҳх]а[\s\-–]*смета|loyiha[\s\-–]*smeta|проектно[\s\-–]*смет|\bПСД\b|\bLSH\b|ишчи\s+лойи[ҳх]|ishchi\s+loyiha|рабоч\w*\s+проект|\bРД\b|лойи[ҳх]алаш|loyihalash|проектирован|loyiha[\s\-–]*hujjat|лойи[ҳх]а[\s\-–]*[ҳх]ужжат|проектн\w*\s+документ|лойи[ҳх]а[\s\-–]*қидирув|loyiha[\s\-–]*qidiruv|проектно[\s\-–]*изыскат)'
# Проектные формулировки в наименовании услуги (классификатор)
$designSvc = '(лойи[ҳх]|loyiha|проект|смет|smeta)'
# Не ПСД: экспертиза, обследование, надзор, геология, топосъёмка, калибровка, мастер-план
$exclude = '(экспертиз|ekspertiz|текширув|tekshiruv|назорат|nazorat|надзор|калибр|геолог|geolog|топограф|topograf|мастер[\s\-]*(план|режа)|кадастр)'
$rxOpt = [Text.RegularExpressions.RegexOptions]::IgnoreCase

function Get-Kind([string]$lotName, [string[]]$svcCodes, [string[]]$svcNames) {
    $svcText = ($svcNames -join ' ; ')
    $codeHit = $false
    for ($k = 0; $k -lt $svcCodes.Count; $k++) {
        $c = $svcCodes[$k]; $n = if ($k -lt $svcNames.Count) { $svcNames[$k] } else { '' }
        if ($c -match '^71\.1[12]' -and [regex]::IsMatch($n, $designSvc, $rxOpt) -and -not [regex]::IsMatch($n, $exclude, $rxOpt)) { $codeHit = $true }
    }
    $nameHit = [regex]::IsMatch($lotName, $psdName, $rxOpt) -and -not [regex]::IsMatch($lotName, $exclude, $rxOpt)
    # Если у лота есть коды услуг и ни один не из раздела 71 (проектирование) — это не ПСД
    # (например, «перевозка грузов по рабочему проекту»)
    if ($nameHit -and $svcCodes.Count -gt 0 -and -not ($svcCodes | Where-Object { $_ -match '^71\.' })) { $nameHit = $false }
    if ($codeHit -or $nameHit) { return 'psd' }
    return $null
}

$out = New-Object System.Collections.ArrayList
# время сбора — по Ташкенту (UTC+5), независимо от часового пояса компьютера/сервера
$meta = [ordered]@{ generatedAt = ([DateTime]::UtcNow.AddHours(5)).ToString('yyyy-MM-ddTHH:mm:ss'); sources = [ordered]@{}; errors = @() }

# =====================================================================
# 1. shaffofxarid.uz — лоты типа «Loyiha-smeta hujjatlarini ishlab chiqish» (lot_type=2), статус «Faol» (2)
# =====================================================================
Write-Host "[1/4] shaffofxarid.uz ..."
try {
    $page = 1; $cnt = 0; $list = @()
    do {
        $j = Get-Json "https://api.shaffofxarid.uz/api/tender/get-all-tenders?per_page=100&page=$page&status=2&lot_type=2"
        $list += @($j.data)
        $page++
    } while ($j.meta -and $page -le [int]$j.meta.last_page)
    Write-Host "  лотов ПСД: $($list.Count), загружаю карточки"
    $det = Get-JsonMany ($list | ForEach-Object { "https://api.shaffofxarid.uz/api/tender/tender/$($_.id)" })
    foreach ($x in $list) {
        $dj = $det["https://api.shaffofxarid.uz/api/tender/tender/$($x.id)"]
        $d = if ($dj -and $dj.data) { $dj.data } else { $null }
        $type = S $x.type
        $proc = switch ($type) { 'best-offer' { 'Eng yaxshi takliflarni tanlash (отбор лучших предложений)' } 'invitation' { "Taklif so'rovi (запрос предложений)" } 'tender' { 'Tender (тендер)' } default { $type } }
        $rating = S $x.category_score.name
        $complex = if ($d) { S $d.complexity_category } else { '' }
        $cat = @()
        if ($rating) { $cat += "рейтинг организации в «Shaffof qurilish» не ниже «$rating»" } else { $cat += 'без требования к рейтингу' }
        if ($d -and $d.object_type) { $cat += "сфера рейтинга: $(S $d.object_type)" }
        if ($complex) { $cat += "категория сложности (опасности) объекта: $complex" }
        $req = @()
        if ($x.object_type) { $req += "Отрасль объекта: $(S $x.object_type.name)" }
        if ($d -and $d.soxa) { $req += "Сфера объекта: $(S $d.soxa)" }
        if ($x.service_type) { $req += "Вид работ: $(S $x.service_type.name)" }
        if ($d -and $d.financial_source) { $req += "Источник финансирования: $(S $d.financial_source)" }
        if ($x.offer_coefficient) { $req += "Максимальное снижение цены предложения: до $($x.offer_coefficient)%" }
        if ($d -and $d.end_term_work_days) { $req += "Срок выполнения работ: $($d.end_term_work_days) раб. дн." }
        if ($d -and $d.asos) { $req += "Основание: $(S $d.asos)" }
        if ($d -and $d.request_proposal -and $d.request_proposal.file) { $req += "Документация: $(S $d.request_proposal.file)" }
        [void]$out.Add([ordered]@{
            src = 'shaffof'; srcName = 'shaffofxarid.uz'
            url = "https://shaffofxarid.uz/tender/$type/$($x.id)"
            number = S $x.unique_name; title = S $x.name; procType = $proc; kind = 'psd'
            regionRaw = S $x.region.name; districtRaw = S $x.district.name; address = $(if ($d) { S $d.address } else { '' })
            customer = S $x.customer.name; customerInn = $(if ($d) { S $d.customer.inn } else { '' })
            cost = [double]$x.start_price; currency = "UZS"; vat = ([int]$x.with_nds -eq 1)
            published = S $x.confirmed_date; deadline = S $x.placement_term; workEnd = S $x.end_term_work; workTerm = ''
            rating = $rating; complexity = $complex; category = (($cat -join '; ').Substring(0,1).ToUpper() + ($cat -join '; ').Substring(1))
            program = S $x.dastur; services = @(); requirements = $req
        })
        $cnt++
    }
    $meta.sources['shaffof'] = $cnt
} catch { $meta.errors += "shaffofxarid.uz: $($_.Exception.Message)"; Write-Warning $_ }

# =====================================================================
# 2. etender.uzex.uz — все активные лоты (TypeId 1 = отбор, 2 = тендер) + карточка каждого лота
# =====================================================================
Write-Host "[2/4] etender.uzex.uz ..."
try {
    $lots = @()
    foreach ($tp in 1, 2) {
        for ($f = 1; $f -lt 20000; $f += 100) {
            $j = Send-Json 'https://apietender.uzex.uz/api/common/TradeList' @{ TypeId = $tp; From = $f; To = $f + 99; System_Id = 0 }
            $arr = @($j); if ($arr.Count -eq 0 -or $null -eq $arr[0].id) { break }
            $lots += $arr
            if ($arr.Count -lt 100) { break }
        }
    }
    Write-Host "  активных лотов: $($lots.Count), загружаю карточки"
    $urls = $lots | ForEach-Object { "https://apietender.uzex.uz/api/common/GetTrade/$($_.id)/0" }
    $det = Get-JsonMany $urls
    $cnt = 0
    foreach ($x in $lots) {
        $d = $det["https://apietender.uzex.uz/api/common/GetTrade/$($x.id)/0"]
        $prods = @()
        if ($d) {
            foreach ($pf in 'budget_products', 'products') {
                $raw = $d.$pf
                if ($raw -is [string] -and $raw.Length -gt 2) { try { $prods += @($raw | ConvertFrom-Json) } catch {} }
                elseif ($raw -and -not ($raw -is [string])) { $prods += @($raw) }
            }
        }
        $codes = @($prods | ForEach-Object { S $_.Product_Code })
        $names = @($prods | ForEach-Object { (S $_.Product_Name) + ' ' + (S $_.Description) })
        $kind = Get-Kind (S $x.name) $codes $names
        if (-not $kind) { continue }

        # Требования из критериев оценки и квалификационных полей
        $req = @()
        if ($d) {
            foreach ($fld in @($d.js_fields) + @($d.js_qualification_fields)) {
                if ($null -eq $fld) { continue }
                $t = S $fld.description; if (-not $t) { $t = S $fld.label }
                if ($t) { $req += ($t -replace '\s+', ' ') }
            }
        }
        $req = @($req | Select-Object -Unique)
        $catLines = @($req | Where-Object { $_ -match '(лиценз|litsenz|рейтинг|reyting|тоифа|toifa|категор|kategor|малака|malaka)' })
        $category = if ($catLines.Count) { ($catLines -join ' | ') } else { 'Специальных требований к категории не указано (см. документацию)' }

        $p0 = $prods | Select-Object -First 1
        $term = if ($p0 -and $p0.Delivery_Term) { "$($p0.Delivery_Term) дн." } else { '' }
        $extra = @()
        if ($d) {
            if ($d.valuation_name) { $extra += "Метод оценки: $(S $d.valuation_name)" }
            if ($d.advance_payment_perc) { $extra += "Аванс: $($d.advance_payment_perc)%" }
            if ($d.pledge_name) { $extra += "Залог: $(S $d.pledge_name)" }
            if ($d.financing_source) { $extra += "Источник финансирования: $(S $d.financing_source)" }
        }
        [void]$out.Add([ordered]@{
            src = 'etender'; srcName = 'etender.uzex.uz'
            url = "https://etender.uzex.uz/lot/$($x.id)"
            number = S $x.display_no; title = S $x.name
            procType = $(if ($d -and $d.type_name) { S $d.type_name } elseif ($x.type_id -eq 2) { 'Elektron tender' } else { 'Eng yaxshi takliflarni tanlash' })
            kind = $kind
            regionRaw = $(if ($d -and $d.delivering_region_name) { S $d.delivering_region_name } elseif ($d -and $d.customer_region_name) { S $d.customer_region_name } else { S $x.region_name })
            districtRaw = $(if ($d -and $d.delivering_district_name) { S $d.delivering_district_name } elseif ($d -and $d.customer_district_name) { S $d.customer_district_name } else { S $x.district_name })
            address = $(if ($d) { S $d.delivering_address } else { '' })
            customer = S $x.seller_name; customerInn = S $x.seller_tin
            cost = [double]$x.cost; currency = S $x.currency_codeabc; vat = $null
            published = S $x.start_date; deadline = S $x.end_date; workEnd = ''; workTerm = $term
            rating = ''; category = $category; program = ''
            services = @(for ($k = 0; $k -lt $codes.Count; $k++) { "$($codes[$k]) $(S $prods[$k].Product_Name)" }) | Select-Object -Unique
            requirements = @($extra + $req)
        })
        $cnt++
    }
    $meta.sources['etender'] = $cnt
} catch { $meta.errors += "etender.uzex.uz: $($_.Exception.Message)"; Write-Warning $_ }

# =====================================================================
# 3. xt-xarid.uz (Hayot Birja) — открытые тендеры и отборы
# =====================================================================
Write-Host "[3/4] xt-xarid.uz ..."
try {
    $cnt = 0
    foreach ($ref in 'ref_tender_public', 'ref_selection_public') {
        for ($off = 0; $off -lt 20000; $off += 100) {
            # xt-xarid ограничивает частоту запросов из-за рубежа (из США — 1 запрос в минуту).
            # При ответе «Превышено ... количество запросов» ждём и повторяем (до 8 раз).
            for ($try = 1; $try -le 8; $try++) {
                $j = Send-Json 'https://api.xt-xarid.uz/rpc' @{ id = 1; jsonrpc = '2.0'; method = 'ref'; params = @{ ref = $ref; op = 'read'; limit = 100; offset = $off; filters = @{ status = 'open' } } }
                if ($j.error -and ([string]$j.error.message) -match 'Превышено|количество запросов') {
                    Write-Host "  xt-xarid: лимит запросов, жду 62 с (попытка $try/8)"
                    Start-Sleep -Seconds 62
                } else { break }
            }
            # Ответ без поля result = ошибка/блокировка площадки, а не «0 лотов»
            if ($null -eq $j -or -not ($j.PSObject.Properties.Name -contains 'result')) {
                throw "площадка вернула ошибку: $(if ($j.error) { $j.error.message } else { 'пустой ответ' })"
            }
            $arr = @($j.result); if ($arr.Count -eq 0 -or $null -eq $arr[0]) { break }
            foreach ($x in $arr) {
                $gm = @($x.meta.good_maps)
                $codes = @($gm | ForEach-Object { (S $_.id) -replace '_', '-' })
                $names = @($gm | ForEach-Object { S $_.name })
                $kind = Get-Kind (S $x.name) $codes $names
                if (-not $kind) { continue }
                $ap = @($x.meta.area_path | ForEach-Object { S $_.name } | Where-Object { $_ -and $_ -notmatch 'Республика Узбекистан' })
                $title = S $x.name
                if ($title -match '^ПГЗ из Агенства' -and $names.Count) { $title = "$title — $($names[0])" }
                [void]$out.Add([ordered]@{
                    src = 'xt'; srcName = 'xt-xarid.uz'
                    url = "https://xt-xarid.uz/procedure/$($x.id)/core"
                    number = S $x.id; title = $title
                    procType = $(if ($ref -eq 'ref_tender_public') { 'Тендер' } else { 'Отбор наилучших предложений' })
                    kind = $kind
                    regionRaw = $(if ($ap.Count) { $ap[0] } else { '' }); districtRaw = $(if ($ap.Count -ge 3) { $ap[2] } elseif ($ap.Count -ge 2) { $ap[1] } else { '' })
                    address = ''; customer = S $x.company_name; customerInn = S $x.meta.company_inn
                    cost = [double]$x.totalcost; currency = 'UZS'; vat = $null
                    published = S $x.publicated_at; deadline = S $x.close_at; workEnd = ''; workTerm = ''
                    rating = ''; category = 'См. закупочную документацию на площадке'; program = ''
                    services = @(for ($k = 0; $k -lt $codes.Count; $k++) { "$($codes[$k]) $($names[$k])" }) | Select-Object -Unique
                    requirements = @()
                })
                $cnt++
            }
            if ($arr.Count -lt 100) { break }
        }
    }
    $meta.sources['xt'] = $cnt
} catch { $meta.errors += "xt-xarid.uz: $($_.Exception.Message)"; Write-Warning $_ }

# =====================================================================
# 4. xarid.uzex.uz — «Taklif so'rovi» (запрос предложений)
#    В публичном списке есть только раздел классификатора, поэтому берём
#    лоты раздела «архитектура и инженерно-техническое проектирование».
# =====================================================================
Write-Host "[4/4] xarid.uzex.uz (Taklif so'rovi) ..."
try {
    $cnt = 0
    for ($f = 1; $f -lt 20000; $f += 200) {
        $j = Send-Json 'https://xarid-api-prequest.uzex.uz/api/Public/GetLots' @{ from = $f; to = $f + 199 }
        $arr = @($j.Data); if ($arr.Count -eq 0 -or $null -eq $arr[0]) { break }
        foreach ($x in $arr) {
            if ((S $x.categoryName) -notmatch '(проектирован|loyihala|лойиҳала)') { continue }
            [void]$out.Add([ordered]@{
                src = 'xarid'; srcName = 'xarid.uzex.uz'
                url = 'https://xarid.uzex.uz/request-proposal/3/list'
                number = S $x.displayId; title = "Запрос предложений: $(S $x.categoryName)"
                procType = "Taklif so'rovi (запрос предложений)"; kind = 'related'
                regionRaw = S $x.territorialName; districtRaw = ''; address = S $x.address
                customer = S $x.customerName; customerInn = S $x.customerInn
                cost = [double]$x.startCost; currency = 'UZS'; vat = $null
                published = S $x.startDate; deadline = S $x.endDate; workEnd = ''; workTerm = ''
                rating = ''; category = 'См. карточку лота на площадке (поиск по номеру лота)'; program = ''
                services = @(S $x.categoryName); requirements = @()
            })
            $cnt++
        }
        if ($arr.Count -lt 200) { break }
    }
    $meta.sources['xarid'] = $cnt
} catch { $meta.errors += "xarid.uzex.uz: $($_.Exception.Message)"; Write-Warning $_ }

# Снимок только что собранных (свежих) данных — для отправки с ПК
$freshItems = @($out.ToArray())
$freshSources = [ordered]@{}; foreach ($k in $meta.sources.Keys) { $freshSources[$k] = $meta.sources[$k] }

# --- Защита от сбоев ---------------------------------------------------
# Если площадка не ответила, оставляем её лоты из предыдущего успешного запуска,
# чтобы автообновление при плохой связи не «обнуляло» приложение.
$path = Join-Path $PSScriptRoot 'index.html'
$html = [IO.File]::ReadAllText($path, $utf8)
$failed = @('shaffof', 'etender', 'xt', 'xarid' | Where-Object { -not $meta.sources.Contains($_) })

# 1) Сначала — свежие данные, присланные ПК из Узбекистана (regional.json, не старше 3 суток)
$regPath = Join-Path $PSScriptRoot 'regional.json'
if ($failed.Count -and (Test-Path $regPath)) {
    try {
        $reg = [IO.File]::ReadAllText($regPath, $utf8) | ConvertFrom-Json
        $regTime = [datetime]::ParseExact($reg.generatedAt, 'yyyy-MM-ddTHH:mm:ss', $null)
        $ageH = (([DateTime]::UtcNow.AddHours(5)) - $regTime).TotalHours
        if ($ageH -le 72) {
            foreach ($src in @($failed)) {
                if (-not ($reg.sources.PSObject.Properties.Name -contains $src)) { continue }
                $items = @($reg.items | Where-Object { $_.src -eq $src })
                foreach ($k in $items) { [void]$out.Add($k) }
                $meta.sources[$src] = "$($items.Count) (собрано с ПК в Узбекистане $($regTime.ToString('dd.MM HH:mm')))"
                $failed = @($failed | Where-Object { $_ -ne $src })
                Write-Host "  ${src}: взято $($items.Count) лотов из regional.json ($([int]$ageH) ч назад)"
            }
        } else { Write-Warning "regional.json устарел ($([int]$ageH) ч) — не используется" }
    } catch { Write-Warning "Не удалось прочитать regional.json: $_" }
}
# Сообщения об ошибках для площадок, данные которых пришли с ПК, не показываем
$okNames = @{ shaffof = 'shaffofxarid.uz'; etender = 'etender.uzex.uz'; xt = 'xt-xarid.uz'; xarid = 'xarid.uzex.uz' }
$meta.errors = @($meta.errors | Where-Object { $e = $_; -not ($okNames.Keys | Where-Object { $failed -notcontains $_ -and $e -like "$($okNames[$_])*" }) })

# 2) Если и этого нет — лоты из предыдущего обновления
if ($failed.Count) {
    $m = [regex]::Match($html, 'window\.TENDERS = (.*);\s*\r?\n//</DATA>', [Text.RegularExpressions.RegexOptions]::Singleline)
    if ($m.Success) {
        try {
            # В PowerShell 5.1 ConvertFrom-Json отдаёт массив одним объектом — разворачиваем его явно
            $oldParsed = $m.Groups[1].Value.Replace('<\/', '</') | ConvertFrom-Json
            $old = @($oldParsed | ForEach-Object { $_ })
            foreach ($src in $failed) {
                $keep = @($old | Where-Object { $_.src -eq $src })
                foreach ($k in $keep) { [void]$out.Add($k) }
                $meta.sources[$src] = "$($keep.Count) (из прошлого обновления)"
                Write-Warning "$src недоступен — оставлено $($keep.Count) лотов из прошлого обновления"
            }
        } catch { Write-Warning "Не удалось прочитать прежние данные: $_" }
    }
}
if ($failed.Count -eq 4 -and $out.Count -eq 0) {
    Write-Warning "Ни одна площадка не ответила — index.html не изменён."
    try { Stop-Transcript | Out-Null } catch {}
    exit 1
}

# --- Запись данных в index.html -----------------------------------------
$meta.total = $out.Count
$json = $out | ConvertTo-Json -Depth 6 -Compress
if ($out.Count -eq 1) { $json = "[$json]" }
if ($out.Count -eq 0) { $json = '[]' }
$metaJson = $meta | ConvertTo-Json -Depth 4 -Compress
# Данные встраиваются прямо в index.html между метками //<DATA> и //</DATA>,
# поэтому приложение — один самодостаточный файл.
$payload = "window.TENDERS_META = $metaJson;`nwindow.TENDERS = $json;"
$payload = $payload.Replace('</', '<\/')
$start = $html.IndexOf('//<DATA>'); $end = $html.IndexOf('//</DATA>')
if ($start -lt 0 -or $end -lt $start) { throw "В index.html не найдены метки //<DATA> ... //</DATA>" }
$html = $html.Substring(0, $start + 8) + "`n" + $payload + "`n" + $html.Substring($end)
[IO.File]::WriteAllText($path, $html, $utf8)
Write-Host "Готово: $($out.Count) лотов -> $path"
$meta.sources.GetEnumerator() | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Key, $_.Value) }
if ($meta.errors.Count) { Write-Warning ("Ошибки: " + ($meta.errors -join '; ')) }

# --- Режим ПК: отправка regional.json в репозиторий GitHub ---------------
if ($PushToGitHub) {
    try {
        $tokFile = Join-Path $PSScriptRoot 'github-token.dat'
        if (-not (Test-Path $tokFile)) { throw "нет файла github-token.dat — запустите «Сохранить токен GitHub.cmd»" }
        # Токен хранится зашифрованным средствами Windows (DPAPI): расшифровать его может только этот пользователь на этом ПК
        $sec = Get-Content $tokFile -Raw | ConvertTo-SecureString
        $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))

        $regObj = [ordered]@{ generatedAt = $meta.generatedAt; sources = $freshSources; items = $freshItems }
        $regJson = $regObj | ConvertTo-Json -Depth 6 -Compress
        [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'regional.json'), $regJson, $utf8)

        $gh = New-Object System.Net.Http.HttpClient
        $gh.Timeout = [TimeSpan]::FromSeconds(120)
        $gh.DefaultRequestHeaders.Add('User-Agent', 'psd-tenders-pc')
        $gh.DefaultRequestHeaders.Add('Accept', 'application/vnd.github+json')
        $gh.DefaultRequestHeaders.Add('Authorization', "Bearer $token")
        $api = "https://api.github.com/repos/$Repo/contents/regional.json"
        $sha = $null
        $r = $gh.GetAsync("$api`?ref=main").GetAwaiter().GetResult()
        if ($r.IsSuccessStatusCode) { $sha = ($r.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json).sha }
        elseif ([int]$r.StatusCode -ne 404) { throw "GitHub ответил $([int]$r.StatusCode) при чтении regional.json (проверьте токен)" }
        $body = [ordered]@{
            message = "Данные с ПК в Узбекистане $($meta.generatedAt)"
            content = [Convert]::ToBase64String($utf8.GetBytes($regJson))
            branch  = 'main'
        }
        if ($sha) { $body.sha = $sha }
        $content = New-Object System.Net.Http.StringContent(($body | ConvertTo-Json -Compress), $utf8, 'application/json')
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Put, $api)
        $req.Content = $content
        $r = $gh.SendAsync($req).GetAwaiter().GetResult()
        if (-not $r.IsSuccessStatusCode) { throw "GitHub ответил $([int]$r.StatusCode): $($r.Content.ReadAsStringAsync().GetAwaiter().GetResult())" }
        Write-Host "regional.json отправлен на GitHub ($($freshItems.Count) лотов) — облако пересоберёт сайт."
    } catch { Write-Warning "Не удалось отправить данные на GitHub: $($_.Exception.Message)" }
}
try { Stop-Transcript | Out-Null } catch {}
