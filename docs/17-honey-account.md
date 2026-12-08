# 17 - Ansatili (honey account)

Tein 7.-8.12.2026.

Edelliset vaiheet olivat hyökkääjän puolelta ([14](14-kali-recon-enumeration.md), [15](15-bloodhound-attack-paths.md))
ja kovennusta ([16](16-hardening.md)). Tämä on puolustajan puolelta: **havainto**. Vaikka kaikkea ei
estäisi, haluan tietää, jos joku yrittää.

**Ansatili** (honey account, yleisemmin **honeypot**-tili) on tili, jota kukaan ei oikeasti käytä. Sillä ei tehdä mitään, eikä sitä mainita
missään. Juuri siksi *jokainen* kirjautumisyritys siihen on epäilyttävä: oikea työntekijä ei vahingossa
kirjaudu tilille, jota ei ole olemassa hänelle. Enumerointia tekevä hyökkääjä sen sijaan näkee tilin
käyttäjälistassa ja kokeilee siihen salasanaa. Silloin hälytys lähtee.

## 1. Tili

Loin `svc_backup`-nimisen tilin IT-OU:hun. Nimi on tahallaan houkutteleva: "palveluntili" kuulostaa
sellaiselta, jolla olisi oikeuksia. Salasana on pitkä ja satunnainen, eikä sitä ole talletettu
mihinkään – kenenkään ei ole tarkoitus kirjautua sillä.

```powershell
$pw = [System.Web.Security.Membership]::GeneratePassword(24, 6)
New-ADUser -Name 'svc_backup' -SamAccountName 'svc_backup' `
    -Path 'OU=IT,OU=Users,OU=JuhaLab,DC=juhalab,DC=internal' `
    -AccountPassword (ConvertTo-SecureString $pw -AsPlainText -Force) `
    -Enabled $true -Description 'Backup service account'
```

![Ansatili luotu](../screenshots/84-honey-account-created.png)

## 2. Auditointi päälle

Hälytys vaatii, että DC kirjaa epäonnistuneet kirjautumiset. Tarkistin oletustilan:

```powershell
auditpol /get /category:*
```

![Auditointi ennen](../screenshots/85-auditpol-check.png)

Account Logon -tapahtumat (Kerberos ja NTLM) kirjattiin vain **Success**-tilassa. Epäonnistunut
yritys eli juuri se mitä ansa tarvitsee ei siis jäänyt lokiin.

Laitoin myös **Failure**-kirjauksen päälle GPO:lla, en käsin `auditpol`illa, jotta asetus pysyy ja
koskee kaikkia DC:itä. GPO `GPO-DC-AuditLogon` on linkitetty **Domain Controllers** -OU:hun:
Computer Configuration → Policies → Windows Settings → Security Settings → Advanced Audit Policy →
Account Logon ja Logon/Logoff, molemmat Success + Failure.

![GPO: Account Logon](../screenshots/86-gpo-audit-account-logon.png)

`gpupdate /force`, ja asetus näkyy nyt myös `auditpol`issa:

![Auditointi jälkeen](../screenshots/87-auditpol-after-gpo.png)

> **Advanced Audit Policy** vs. vanha "Audit account logon events": uusi on tarkempi (voi valita
> alakategoriat erikseen) ja jyrää vanhan, jos molempia vahingossa asettaa. Käytin siksi vain uutta.

## 3. Hälytysskripti ja ajastin

[`Invoke-HoneyAlert.ps1`](../scripts/Invoke-HoneyAlert.ps1) (DC01:llä `C:\Scripts`) lukee Security-lokista
uudet tapahtumat, jotka koskevat `svc_backup`ia, ja kirjoittaa jokaisesta yhden rivin tiedostoon
`C:\HoneyAlerts\honey-alerts.log`.

**Tapahtumakoodeista.** Windows kirjaa jokaisen tietoturvatapahtuman Security-lokiin omalla
numerollaan (Event ID). Kirjautumisen epäonnistuminen tuottaa eri koodin riippuen siitä, millä tavalla
tiliä yritettiin käyttää. Domainissa autentikointi menee kahta reittiä – **Kerberos** (nykyaikainen,
oletus) ja **NTLM** (vanha, mutta yhä käytössä) – ja esimerkiksi `nxc smb` käyttää NTLM:ää. Siksi ansan
pitää kuunnella molempia. Seuratut koodit:

| EventID | Milloin syntyy | Mitä kertoo |
|---|---|---|
| 4625 | Kirjautuminen epäonnistui (yleinen) | *Että* yritys tehtiin ja **mistä** – sisältää lähde-IP:n |
| 4771 | Kerberos-esitarkistus epäonnistui | Kerberos-reittiä yritettiin väärällä salasanalla |
| 4776 | NTLM-salasanan tarkistus (onnistunut tai ei) | NTLM-reittiä yritettiin; ei sisällä lähde-IP:tä |

Käytännössä yksi kirjautumisyritys tuottaa usein **monta** näistä yhtä aikaa (esim. 4776 + 4625), koska
sama tapahtuma kirjautuu eri näkökulmista. Siksi ansa kuuntelee kaikkia kolmea: yksikin niistä riittää
laukaisemaan hälytyksen, ja yhdessä ne kertovat sekä *että* tiliä kokeiltiin että *mistä* se tuli.

Skripti **muistaa** viimeksi käsitellyn tapahtuman `RecordID`:n (`last-record.txt`), joten sama
tapahtuma ei kirjaudu kahdesti. Tämä oli tarpeen, koska ajastin käynnistyy jokaisesta osumasta ja
yksi kirjautumisyritys synnyttää usein monta tapahtumaa.

Ajastimen (Task Scheduler, tehtävä `HoneyAlert-svc_backup`) liipaisin ei ole aikataulu vaan
**tapahtuma**: kun Security-lokiin tulee 4625/4771/4776 ja kohteena on `svc_backup`, tehtävä ajaa
skriptin. Liipaisu tehtiin mukautetulla XPath-suotimella, jotta se reagoi vain oikeaan tiliin eikä
jokaiseen epäonnistuneeseen kirjautumiseen. Tehtävä ajetaan SYSTEM-tunnuksella (oikeus lukea
Security-lokia).

![Task Scheduler](../screenshots/88-task-scheduler-honeyalert.png)

## 4. Testi Kalilta

Tein yhden kirjautumisyrityksen ansatiliin Kalilta (10.0.2.101) väärällä salasanalla. En tiedä oikeaa
salasanaa enkä tarvitse sitä. Ansan idea on, että jo *kosketus* riittää hälytykseen. Yksi yritys ei
myöskään lukitse tiliä (koska raja on 5).

```bash
nxc smb 10.0.2.10 -u svc_backup -p 'Hunter2Fake!' --smb-timeout 15
# [-] juhalab.internal\svc_backup:Hunter2Fake! STATUS_LOGON_FAILURE
```

Kirjautuminen torjuttiin oikein, ja hälytysloki sai heti uudet rivit:

![Hälytysloki](../screenshots/89-honey-alert-log.png)

```
8.12.2026 12:44:43  ALERT: honey account svc_backup touched | EventID 4776 | Source unknown
8.12.2026 12:44:43  ALERT: honey account svc_backup touched | EventID 4625 | Source 10.0.2.101
```

Yksi yritys tuotti kaksi tapahtumaa. **4776** (NTLM-tarkistus) kertoo että tiliä kokeiltiin, mutta
tapahtumassa ei ole lähde-IP-kenttää, siksi "unknown". **4625** (epäonnistunut kirjautuminen) kertoo
*mistä*: lähde-IP 10.0.2.101 eli Kali. Yhdessä ne antavat kokonaiskuvan. (Aiemmat `Source ::1`
-rivit olivat oman testini jälkiä DC01:ltä itseltään, `::1` = localhost.)

## Haaviin jäi

- Ansan arvo on sen hiljaisuudessa: koska tiliä ei käytetä mihinkään, hälytyksessä ei ole kohinaa –
  jokainen osuma on oikeasti epäilyttävä.
- Auditoinnin oletukset kannattaa tarkistaa. Epäonnistuneita kirjautumisia ei kirjattu lainkaan
  ennen kuin laitoin Failure-auditoinnin päälle.
- Tapahtumapohjainen ajastin on hyödyllinen kuvio: reagoi lokiin heti sen sijaan, että kyselisi
  minuutin välein.
- Sama yritys näkyy monena tapahtumana (4776 + 4625), joten skriptin piti muistaa käsitellyt
  tapahtumat, ettei sama hälytys toistu.
