# NitH (Needle in the Haystack) Recon tool

```bash
    ░█▀█░▀█▀░▀█▀░█░█
    ░█░█░░█░░░█░░█▀█
    ░▀░▀░▀▀▀░░▀░░▀░▀
```

**NitH** és una eina de *reconeixement web* (passiu + actiu) per bug bounty i pentesting. Combina enumeració històrica i validació activa per trobar ràpidament els endpoints que realment importen.

---

## 🚀 Què fa

* **Recon passiu**: Wayback Machine (URLs històriques)
* **Recon actiu**: enumeració i validació en viu
* Filtrat d'endpoints sensibles (backups, configs, APIs, paràmetres…)
* Detecció de vectors amb **GF patterns** (XSS, LFI, SSRF, etc.)
* Resultats centralitzats a `recon_DOMINI/`

---

## 📦 Instal·lació

```bash
git clone https://github.com/carlesreig/nith.git
cd nith
chmod +x *.sh
./install.sh
```

---

## 🔧 Dependències

**Eines externes:**

* waybackurls
* httpx
* gf
* subfinder
* assetfinder (opcional)
* dnsx (opcional)

```bash
go install github.com/tomnomnom/waybackurls@latest
go install github.com/projectdiscovery/httpx/cmd/httpx@latest
go install github.com/tomnomnom/gf@latest
go install github.com/projectdiscovery/subfinder/v2/cmd/subfinder@latest
```

---

## ⚙️ Ús bàsic

```bash
./active_recon.sh
./legacy_recon.sh
```

Introdueix el domini quan el programa el demani.

Tots els resultats s'emmagatzemen a:

```
recon_exemple_com/*.*
```

Durant l'execució es mostren cada 10 segons els processos del recon, el seu
estat i el temps de CPU acumulat. També es mostra el fitxer de resultats
modificat més recentment durant l'execució, la seva mida, l'hora d'actualització
i l'última línia disponible. Si no hi ha fitxers nous, s'indica explícitament.
En un terminal interactiu, cada actualització substitueix l'anterior; quan la
sortida es redirigeix a un fitxer, es conserven les actualitzacions com a registre.
Un procés viu o amb consum de CPU no garanteix que avanci, i algunes eines
retenen resultats en memòria: una hora antiga no implica necessàriament un
bloqueig. Els errors de les eines es mostren al terminal.

En un terminal interactiu, prem `p` per pausar tots els processos del recon i
`r` per reprendre'ls. La pausa només dura mentre el procés i el terminal
continuïn oberts. Prem `s` per aturar les tasques del pas actual i continuar
amb el següent, també mentre està pausat. El pas saltat queda pendent per a
una altra execució i els resultats parcials es conserven; els passos següents
poden fallar si necessiten dades que no s'han generat o completar-se amb dades
parcials (no es repetiran automàticament). `Ctrl+C` atura l'execució; si es torna a executar, es reprèn
des del primer pas pendent, no des del punt exacte dins del pas.
Cal disposar de `setsid` (habitualment proporcionat per util-linux).

## 🧪 Tests

Executa la suite localment amb:

```bash
bash tests/run.sh
```

La suite comprova la sintaxi, els fluxos principals, la represa i la gestió d'un error de dependència. Les eines externes es substitueixen per simulacions i tots els fitxers es creen en directoris temporals; no es fan peticions de xarxa ni escanejos reals. GitHub Actions també executa aquests tests en cada push i pull request.

---

## ⚠️ Nota

Només per a **entorns autoritzats**.

> *Find the needle in a haystack with NitH.*
