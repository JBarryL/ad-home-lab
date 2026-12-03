# 15 - Hyökkääjän näkökulma: hyökkäyspolut BloodHoundilla

Tein 25.–26.11.2026.

Edellisessä vaiheessa ([14 - recon ja enumerointi](14-kali-recon-enumeration.md)) sain password
sprayllä yhden toimivan domain-tunnuksen (euotila) ja katsoin, mitä tavallinen käyttäjä näkee.
Nyt vien saman ajatuksen pidemmälle: kun jalansija on olemassa, **mihin siitä pääsee?** Käsin AD:n
oikeuksia ja ryhmäsuhteita on lähes mahdoton hahmottaa, joten käytän työkalua joka tekee sen
puolestani – **BloodHound**.

Kaikki tehdään omassa suljetussa labraverkossa omia koneita vastaan.

## Työkalut

- **BloodHound CE** – työkalu, joka kerää Active Directorysta kaikki suhteet (käyttäjät, ryhmät,
  oikeudet, sessiot) ja piirtää niistä **graafin**. Sen avulla löytää *hyökkäyspolkuja*: esim. että
  jollakin tavallisella käyttäjällä on mutkan kautta reitti Domain Adminiin. Tämä on sama työkalu,
  jota oikeat pentesterit ja red teamit käyttävät. ("CE" = Community Edition, nykyinen ylläpidetty versio.)
- **SharpHound** – BloodHoundin **datankerääjä**. C#-ohjelma, joka kysyy AD:lta tiedot ja paketoi ne
  zip-tiedostoksi, jonka BloodHound osaa lukea.

Työ meni kahdessa osassa: ensin **keruu** (SharpHound), sitten **analyysi** (BloodHound).

## 1. Miksi keruu tehtiin CLIENT01:ltä eikä Kalilta?

Yritin ensin kerätä datan suoraan Kalilta (bloodhound-python ja NetExecin oma BloodHound-moduuli).
Molemmat kaatuivat samaan seinään. Avaan sen tässä palasina, koska syy oli opettavainen.

**Miten dataa ylipäätään kerätään?** Kerääjä kysyy domain controllerilta kaikki käyttäjät, ryhmät
ja suhteet kyselykielellä nimeltä **LDAP**. Ajattele sitä AD:n "puhelinluettelon hakukielenä" –
sama asia, jolla listasin ryhmät jo edellisessä vaiheessa (`nxc ldap --groups`). LDAP kulkee
porteissa 389 ja 636, jotka näkyivät myös nmap-skannauksessa.

**Miksi se ei onnistunut?** DC01:llä on päällä **LDAP signing pakotettuna**. Se tarkoittaa, että
jokainen LDAP-viesti pitää *sinetöidä*: vastaanottaja voi varmistaa, että viesti tuli oikealta
lähettäjältä eikä sitä ole peukaloitu matkalla. Ilman sinettiä DC kieltäytyy vastaamasta. Tämä on
turvaominaisuus, eli *hyvä* asia.

Sinetin voi saada kuntoon kahdella tavalla, ja juuri tähän ero kiteytyy:

- **LDAPS (portti 636):** koko yhteys vedetään TLS-salauksen sisään, kuten `https`-sivuilla. Tämä
  vaatii, että DC:llä on **varmenne** (sähköinen "henkilötodistus", jonka myöntää AD Certificate
  Services). Tässä labrassa sitä palvelua ei ole asennettu, joten varmennetta ei ole – siksi virheen
  yhteydessä näkyi `channel binding: No TLS cert`.
- **Sealing (portti 389):** Windows osaa sinetöidä viestit ilman erillistä varmennetta,
  sisäänrakennetulla Kerberos/NTLM-koneistolla.

Linux-kerääjät on ohjelmoitu niin, että heti kun signing on pakotettu, ne yrittävät vain
LDAPS-tietä (636). Koska varmennetta ei ollut, yhteys katkesi heti kättelyssä:

```
BloodHound collection failed: LDAPSocketOpenError - socket ssl wrapping error: Connection reset by peer
```

**Miten tämän tein labrassa.** SharpHound on tarkoitettu ajettavaksi domainiin liitetyltä
Windows-koneelta, ja se pyörii jo tavallisen domain-käyttäjän oikeuksilla – Windows hoitaa
sinetöinnin sealingilla portissa 389 automaattisesti, joten LDAPS-varmennetta ei tarvita. Koska en
jaksanut taistella Linux-kerääjien ja LDAP signingin kanssa loputtomiin ja **CLIENT01 on oma
koneeni**, oikaisin: kirjauduin siihen suoraan `JUHALAB\Administrator`-tunnuksella ja ajoin
SharpHoundin sieltä saadakseni datan analysoitavaksi.

Rehellisyyden nimissä kannattaa huomata, ettei tämä ole se, miten oikea hyökkääjä pääsisi datan
luokse. Hän ei voi vain kävellä työasemalle, kirjautua adminina ja sammuttaa virustorjuntaa – hänen
pitäisi ensin *murtaa* jokin domain-kone, ajaa SharpHound varastamansa tavallisen käyttäjän
oikeuksilla ja *kiertää* Defender (ks. seuraava kohta). Yksityiskohta kertoo paljon: admin-oikeudet
eivät olleet SharpHoundia varten lainkaan – se olisi pyörinyt peruskäyttäjälläkin – vaan ainoastaan
Defenderin kytkemistä varten. Juuri se epärealistinen osa (admin + suoja pois) oli puhdas
labra-oikotie. Otin sen tietoisesti, koska tässä dokumentissa kiinnostava osa on **hyökkäyspolkujen
analyysi**, ei se miten zip-tiedosto syntyi.

Lyhyesti: **DC vaatii sinetöidyn LDAP-yhteyden, enkä saanut Linux-kerääjiä läpi (ne osasivat vain
varmennetta vaativan LDAPS:n, jota labrassa ei ollut). Oikaisin ja keräsin datan omalta
Windows-clientiltäni SharpHoundilla – kätevää labrassa, mutta ei realistinen hyökkääjän reitti.**

## 2. Defender esti SharpHoundin – ja se oli hyvä merkki

Latasin SharpHound CE:n (SpecterOps, GitHub) CLIENT01:lle. Lisäsin ensin kansiolle `C:\Tools`
Defender-poikkeuksen, mutta ajo kaatui silti:

```
Unhandled Exception: System.BadImageFormatException: ... the file contains a virus or potentially
unwanted software. (Exception from HRESULT: 0x800700E1)
```

Syyn ymmärtää, kun tajuaa että Defenderillä on **kaksi eri vahtia**:

- **Levyvartija** skannaa tiedostot, jotka tallennetaan tai avataan levyltä. Tämä on se tavallinen
  virustorjunta.
- **Muistivartija (AMSI)** katsoo sen sijaan, mitä koodia **ajetaan juuri nyt koneen muistissa** –
  ei siis tiedostoa levyllä, vaan sitä mitä ohjelma tekee käynnistyttyään. (AMSI = Antimalware Scan
  Interface, Microsoftin rajapinta ajonaikaiseen tarkistukseen.)

Kansiopoikkeus (`Add-MpPreference -ExclusionPath C:\Tools`) puhuu **vain levyvartijalle**: "älä
skannaa tämän kansion tiedostoja". Mutta SharpHound ei pidä kaikkea koodiaan tavallisena tiedostona
levyllä – osa siitä on pakattu .exe:n sisään ja **puretaan suoraan muistiin** vasta ajon aikana. Kun
tämä koodi avautui muistissa, **muistivartija (AMSI)** näki sen, tunnisti työkalun ja tappoi ajon.
Levypoikkeus ei auttanut, koska se koski vain levyä, ei muistia.

Jotta pääsin labrassa eteenpäin, kytkin reaaliaikaisen suojan (johon muistivartija kuuluu) hetkeksi
pois (ensin Tamper Protection, sitten Real-time protection) – ja **laitoin ne takaisin päälle heti
keruun jälkeen**.

**Opetus puolustajalle:** Defender tuotti tässä oikeaa suojaa. Pelkkä kansiopoikkeus ei riittänyt
hyökkääjälle, koska muistiskannaus tunnisti työkalun silti. Oikeassa hyökkäyksessä tämä tarkoittaa,
että valmiit työkalut eivät mene läpi sellaisenaan – ne pitäisi naamioida tai muokata, mikä nostaa
rimaa ja antaa puolustukselle mahdollisuuden havaita yritys.

## 3. Keruu ja siirto Kalille

Kun suoja oli hetkeksi pois, SharpHound ajettiin:

```powershell
cd C:\Tools\SharpHound
.\SharpHound.exe -c All --outputdirectory C:\Tools\SharpHound
```

Keruu valmistui sekunneissa (`Enumeration finished`, 338 objektia) ja tuotti
`<aikaleima>_BloodHound.zip`.

Siirsin zipin Kalille käyttäen **IT-Sharea** – samaa jaettua kansiota, jonka tein
[vaiheessa 10](10-shared-folder-drive-map.md). Kopioin zipin CLIENT01:ltä jakoon, ja hain sen
Kalille euotilan oikeuksilla (joilla on jakoon READ):

```bash
nxc smb 10.0.2.10 -u euotila -p 'Welcome2026!' --share IT-Share --get-file 20261126125100_BloodHound.zip ./20261126125100_BloodHound.zip
```

## 4. BloodHound CE käyntiin Kalilla

Asensin BloodHound CE:n Kalin omasta pakettivarastosta (natiivi asennus, ei vaadi Dockeria):

```bash
sudo apt install -y bloodhound
sudo bloodhound-setup
sudo bloodhound-start
```

Web-käyttöliittymä nousi osoitteeseen `http://127.0.0.1:8080` (oletustunnus admin/admin, joka
pakotetaan heti vaihtamaan).

**Vastaan tuli muistiongelma:** ensimmäisellä käynnistyksellä palvelu kaatui heti
(`systemctl status bloodhound` näytti `Result: oom-kill`). BloodHound CE pyörittää taustalla sekä
PostgreSQL- että neo4j-tietokantaa, ja Kalin **3 GB RAM ei riittänyt**. Koska analyysiin ei enää
tarvita DC01:tä tai CLIENT01:tä (kaikki data on jo zipissä), sammutin muut VM:t ja **nostin Kalin
muistin 6 GB:iin**. Sen jälkeen palvelu pysyi pystyssä.

Latasin zipin sisään käyttöliittymän **Administration → File Ingest** -kohdasta. Tarkistin että data
tuli perille hakemalla euotilan – kaikki attribuutit näkyivät oikein:

![euotilan node BloodHoundissa](../screenshots/71-bloodhound-euotila-node.png)

## 5. Löydökset

### Ketkä ovat Domain Admineja?

Ajoin valmiin kyselyn **Find all Domain Admins**:

![Domain Admins -jäsenet](../screenshots/72-bloodhound-domain-admins.png)

Ainoa Domain Admin on sisäänrakennettu **Administrator**. Molemmat nodet on merkitty timanttikuvakkeella
= BloodHound pitää niitä **Tier Zero / high value** -kohteina (ympäristön arvokkaimmat tilit). Pieni
ja selkeä tilanne – juuri niin kuin pitää.

### Pääseekö euotila adminiksi?

Merkitsin euotilan **Owned**-tilaan (= jalansija, jonka olen jo murtanut) ja etsin **Pathfinding**-
toiminnolla lyhimmän polun euotilasta Domain Adminsiin. Tulos:

> **Path not found** – euotilalla ei ole hyökkäyspolkua Domain Adminiin.

Tämä on hyvä tulos puolustuksen kannalta: tavallisella käyttäjällä ei ole piilotettua
eskalaatioreittiä ylöspäin. Oikeudet on annettu ryhmien kautta ilman ylimääräisiä delegaatioita,
eikä mikään mutka vie peruskäyttäjästä adminiksi. "Ei polkua" on yhtä arvokas löydös kuin polun
löytäminen – se vahvistaa, että least privilege toimii.

### Missä Domain Admin on kirjautuneena?

Tämä oli kiinnostavin löydös. Katsoin Administrator-tilin **Sessions**-tiedot eli millä koneilla se
on kirjautuneena:

![Administratorin sessiot](../screenshots/73-bloodhound-admin-sessions.png)

Domain Admin on kirjautuneena **sekä DC01:lle että CLIENT01:lle** (`HasSession`-reunat). "Sessio"
tarkoittaa, että tili on sillä hetkellä kirjautuneena koneelle – ja tässä on se, mikä tekee
työaseman (CLIENT01) sessiosta vaarallisen:

- Kun käyttäjä kirjautuu Windowsiin, kone pitää hänen tunnuksiaan **muistissa** koko istunnon ajan,
  jottei salasanaa tarvitse näppäillä joka välissä. Niitä säilyttää yksi prosessi nimeltä **LSASS**
  – koneen "tunnusten säilö" ajon aikana.
- Jos hyökkääjä saa **paikalliset admin-oikeudet** koneeseen, hän voi lukea LSASS:n muistin (tähän
  on valmiit työkalut, kuuluisin on Mimikatz) ja poimia sieltä sillä hetkellä kirjautuneina olevien
  käyttäjien salasanatiivisteet ja **Kerberos-tiketit**. Kerberos-tiketti on kuin festariranneke:
  todiste jo tehdystä tunnistautumisesta, jolla pääsee palveluihin ilman salasanaa. Varastetulla
  tiketillä hyökkääjä voi **esiintyä sinä** tietämättä salasanaasi lainkaan.

Ketju kokonaisuudessaan:

1. Hyökkääjällä on euotilan tunnus – tavallinen käyttäjä, **ei suoraa reittiä adminiksi** (näimme:
   path not found).
2. BloodHound paljastaa, että **Domain Admin on kirjautuneena työasemalle** – eli DA:n tunnus on
   juuri nyt CLIENT01:n LSASS-muistissa.
3. Jos hyökkääjä saa paikallisen adminin tuohon **yhteen** työasemaan (jonkin toisen heikkouden
   kautta), hän lukee LSASS:n…
4. …ja poimii sieltä **Domain Adminin** tunnuksen. DA = koko domainin pääkäyttäjä → **koko domain on
   menetetty.**

Ydin: tavallisen työaseman murron **ei pitäisi koskaan** johtaa koko domainin menetykseen. Se johtaa
siihen vain siksi, että arvokas tili (DA) oli kirjautuneena halpaan koneeseen ja jätti tunnuksensa
sen muistiin. Juuri tällaisia epäsuoria oikoteitä BloodHound on tehty löytämään.

Rehellinen lisähuomio: tämä DA-sessio CLIENT01:llä syntyi siksi, että kirjauduin itse Administratorina
työasemalle ajaakseni SharpHoundin (sama labra-oikotie kuin kohdassa 1). Se on silti osuva esimerkki
siitä, miten DA-sessio päätyy työasemalle oikeassakin ympäristössä: arki ajaa ihmiset kirjautumaan
admin-tunnuksella vääriin paikkoihin.

**Korjaus – tieraus (Tier 0).** Ideana on jakaa koneet ja tilit tasoihin arvon mukaan: Tier 0 =
domain controllerit ja Domain Admin -tilit (kruununjalokivet), Tier 2 = tavalliset työasemat (helpoin
murtaa). Arvokasta tiliä ei päästetä laskeutumaan halvalle koneelle: **Domain Admin -tilejä
käytetään vain domain controllereilla, ei koskaan työasemilla.** Näin yhden työaseman murto ei enää
vuoda DA:n tunnuksia. Kun DA-oikeuksia on pakko käyttää, se tehdään erilliseltä, vain hallintaan
varatulta koneelta (PAW = Privileged Access Workstation), jolla ei lueta sähköpostia eikä selata
nettiä. Käytännössä ylläpitäjällä on kaksi tiliä: rajattu arkitili ja erillinen DA-tili pelkkään
hallintaan.

## Mitä tämä tarkoittaa puolustajalle

| Havainto | Puolustus labrassa |
|---|---|
| LDAP signing pakotettu, ei anonyymiä LDAPS:ia → Linux-kerääjät estyivät | DC:n kovennus toimii; keruu vaati pääsyn domain-koneelle |
| Defender nappasi SharpHoundin **muistista** (AMSI), vaikka kansio oli poikkeuksena | Reaaliaikainen suoja tuo oikeaa arvoa – valmiit työkalut eivät mene läpi sellaisenaan |
| Vain yksi Domain Admin (Administrator), merkitty Tier Zeroksi | Admin-tilejä mahdollisimman vähän |
| euotilalla **ei polkua** Domain Adminiin | Least privilege ja siistit delegaatiot; oikeudet ryhmien kautta |
| Domain Admin kirjautuneena **työasemalle** (CLIENT01) | **Korjattu ([16](16-hardening.md)):** erillinen admin-tili työasemille, DA:n kirjautuminen työasemille estetty GPO:lla |

## Mitä opin

- BloodHound näyttää AD:n *suhteina ja polkuina*, ei pelkkänä listana. Se löytää oikoteitä, joita
  käsin ei huomaisi.
- Kerääjän valinta riippuu ympäristöstä: kun DC pakottaa LDAP signingin eikä LDAPS:ia ole, Linux-
  kerääjät eivät toimi ja data haetaan domain-koneelta SharpHoundilla. Este oli itse asiassa merkki
  oikeasta kovennuksesta.
- Defenderin muistiskannaus (AMSI) estää valmiit hakkerointityökalut, vaikka tiedostolle tekisi
  levypoikkeuksen. Puolustus tuo oikeaa arvoa.
- "Ei hyökkäyspolkua" on yhtä tärkeä löydös kuin polun löytäminen – se todistaa, että least
  privilege on kunnossa.
- Domain Admin -sessio työasemalla on vakava riski: se muuttaa yhden koneen murron koko domainin
  menetykseksi. Siksi arvokkaat tilit kuuluvat vain Tier 0 -koneille.
