# 16 - Kovennus: löydösten korjaus

Tein 3.12.2026.

Kalilla ja BloodHoundilla ([14](14-kali-recon-enumeration.md), [15](15-bloodhound-attack-paths.md))
löytyi kaksi korjattavaa asiaa. Tässä ne on korjattu ja testattu.

| Löydös | Korjaus |
|---|---|
| Kuvauskenttä vuoti offboarding-tiedon kaikille domain-käyttäjille (docs/14) | Kentät tyhjennetty, skripti korjattu |
| Domain Admin kirjautuneena työasemalle, tunnukset LSASS:ssa (docs/15) | Erillinen admin-tili työasemille, DA:n kirjautuminen työasemille estetty |

## 1. Kuvauskentät

Description-kentän näkee jokainen domain-käyttäjä. Lähteneiden tileissä luki, miksi ja milloin ne
suljettiin. Sitä tietoa hyökkääjä voi käyttää vaikkapa kalastelussa ("olin ennen Salesissa...").
Tällainen tieto kuuluu HR-järjestelmään tai tikettiin, ei AD:hen.

```powershell
Get-ADUser -Filter * -Properties Description | Where-Object Description | Select-Object SamAccountName, Description
```

![Ennen](../screenshots/74-description-before.png)

```powershell
"jlaine","theikkinen","vkoskinen" | ForEach-Object { Set-ADUser -Identity $_ -Clear Description }
```

![Jälkeen](../screenshots/75-description-after.png)

Jäljelle jäivät vain sisäänrakennettujen tilien oletuskuvaukset. Tilin disabloitu tila näkyy toki
edelleen, mutta syy ja päivämäärä eivät.

**Juurisyy** oli oma offboarding-skriptini ([11](11-offboarding.md)), joka kirjoitti tekstin kuvaukseen.
Nyt [`Disable-LeaverAccount.ps1`](../scripts/Disable-LeaverAccount.ps1) tyhjentää kentän
(`-Clear Description`), joten seuraavan lähtijän kohdalla sama vuoto ei toistu.

## 2. Tieraus: Domain Admin pois työasemilta

Kun DA kirjautuu työasemalle, sen tunnukset jäävät koneen muistiin. Jos joku murtaa sen yhden
työaseman, hän saa koko domainin. Korjauksen ajatus:

- **Tier 0** (DC:t ja DA-tilit): DA-tunnuksilla kirjaudutaan vain DC:lle.
- **Tier 2** (työasemat): niitä hallitaan erillisellä admin-tilillä, jolla ei ole valtaa DC:hen.

### Työaseman admin-tili

CLIENT01 oli vielä oletuskontissa (`CN=Computers`), johon ei voi linkittää GPO:ta. Siirsin sen
omaan OU:hun:

```powershell
Get-ADComputer CLIENT01 | Move-ADObject -TargetPath "OU=Computers,OU=JuhaLab,DC=juhalab,DC=internal"
```

![CLIENT01 siirretty](../screenshots/76-client01-moved-ou.png)

Sitten loin oman OU:n admin-tileille (`JuhaLab\Admin Accounts`), ryhmän `GRP-Workstation-Admins` ja
Eemelille erillisen admin-tilin `adm-euotila`. Arkitili `euotila` on se, jolla luetaan sähköpostia,
ja siihen kalastelu yleensä osuu. Admin-tiliä käytetään vain ylläpitoon.

![Ryhmä ja admin-tili](../screenshots/77-workstation-admins-group.png)

GPO `GPO-Computer-WorkstationAdmins` (linkitetty `JuhaLab\Computers`) lisää ryhmän työasemien
paikalliseen Administrators-ryhmään (Restricted Groups):

![Restricted Groups](../screenshots/78-gpo-restricted-groups.png)

Käytin kohtaa **"This group is a member of"**. Se *lisää* ryhmän. Toinen kohta, "Members of this
group", olisi *korvannut* koko paikallisen Administrators-ryhmän sisällön.

CLIENT01:n uudelleenkäynnistyksen jälkeen `adm-euotila` on koneen admin:

![Paikalliset adminit](../screenshots/79-client01-local-admins.png)

Kun kirjauduin vahingossa `adm-euotila`-tilillä DC01:lle, tuli *"The sign-in method you're trying to
use isn't allowed"*. Tämä on oikein, koska DC:lle saavat oletuksena kirjautua vain adminit, eikä
työaseman admin ole Tier 0.

Uuden tilin ensimmäinen työ oli siivota BloodHound-keruun jäljet CLIENT01:ltä:
Defenderin `C:\Tools`-poikkeus ja SharpHound-kansio. Defenderin reaaliaikasuojaus oli jo palannut
päälle uudelleenkäynnistyksessä.

![Defender-siivous](../screenshots/81-defender-cleanup.png)

### DA:n kirjautumisen esto

GPO `GPO-Computer-DenyTier0Logon` (linkitetty `JuhaLab\Computers`):
Computer Configuration → Policies → Windows Settings → Security Settings → Local Policies →
User Rights Assignment. Viisi Deny-oikeutta ryhmille Domain Admins ja Enterprise Admins, koska
jokainen kirjautumistapa (paikallinen, RDP, verkko, ajastettu tehtävä, palvelu) voi jättää
tunnukset muistiin.

![Deny-oikeudet](../screenshots/82-gpo-deny-tier0-logon.png)

Lukittumisen vaaraa ei ole, koska DC01 on `Domain Controllers`-OU:ssa eikä GPO koske sitä.

**Testi:** `gpupdate /force` CLIENT01:llä, jonka jälkeen kirjautuminen `JUHALAB\Administrator`-tunnuksella
CLIENT01:lle:

![Administrator estetty CLIENT01:llä](../screenshots/83-client01-deny-administrator.png)

Nyt DA ei pääse työasemalle eikä työaseman admin DC:lle.

## Mitä opin

- Hyökkääjän näkökulma kannattaa, koska molemmat löydökset olivat omia virheitäni, joita en olisi
  muuten huomannut.
- Korjaa juurisyy eikä vain oiretta. Kuvausten tyhjentäminen ei riitä, jos skripti kirjoittaa ne takaisin.
- Koneet kannattaa siirtää heti omaan OU:hun, koska oletuskonttiin ei voi linkittää GPO:ta.
- Restricted Groupsissa on iso ero: "Member of" lisää, "Members" korvaa.
- Tieraus: erillinen admin-tili jokaiselle tasolle, ja korkean tason tilien pääsy matalan tason koneille estetään.
