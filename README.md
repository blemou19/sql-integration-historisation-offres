# ⚙️ SQL – Intégration et historisation des offres

Ce projet met en œuvre un **processus d’intégration automatisée de fichiers CSV journaliers** en SQL, avec **table de staging**, **historisation des offres**, **contrôles de cohérence**, **journalisation des traitements** et **sécurisation par contraintes et index**.

Les fichiers sources suivent un nommage journalier de type `DATA_YYYYMMDD.csv`, représentatif d’un flux batch réel en environnement professionnel.

---

## 🎯 Objectifs du projet
- Intégrer quotidiennement des fichiers CSV
- Charger les données dans une **table de staging**
- Historiser les offres (gestion des évolutions dans le temps)
- Garantir la qualité et l’intégrité des données
- Tracer les traitements via une table de journalisation (**ProcessLog**)
- Sécuriser l’intégration grâce à des **index uniques** et des contrôles SQL

---

## 🧱 Architecture des données

### Tables principales
- **STAGING_OFFER**  
  Table intermédiaire recevant les données brutes issues des fichiers CSV journaliers.

- **OFFER**  
  Table métier historisée permettant de conserver l’évolution des offres dans le temps.

- **PROCESS_LOG**  
  Table de journalisation des traitements (date d’exécution, statut, volumes traités, erreurs éventuelles).

---

## 🔄 Processus d’intégration (vue logique)

1. Chargement du fichier CSV journalier (`DATA_YYYYMMDD.csv`) dans la table de staging  
2. Contrôles de cohérence :
   - unicité des identifiants
   - champs obligatoires non nuls
   - détection des doublons  
3. Insertion ou mise à jour historisée dans la table **OFFER**  
4. Enregistrement du traitement dans **PROCESS_LOG**

---

## 🔐 Qualité et sécurisation des données
- Index uniques pour éviter les doublons
- Contraintes d’intégrité référentielle
- Contrôles SQL avant insertion
- Séparation données brutes / données métiers
- Traçabilité complète des traitements

---

## 📂 Contenu du dépôt
- Scripts SQL de création et de traitement des données  
- Dossier `data_sample/` contenant des **exemples de fichiers CSV journaliers** (`DATA_YYYYMMDD.csv`)

> ⚠️ Les fichiers CSV complets ne sont pas versionnés sur GitHub pour des raisons de taille et de confidentialité.  
> Seuls des fichiers d’exemple représentatifs sont fournis.

---

## 📄 Documentation détaillée

La documentation fonctionnelle complète du projet (logique métier, règles d’historisation, contrôles de cohérence, ProcessLog) est disponible ici :

👉 [Consulter la documentation fonctionnelle (Word)](https://1drv.ms/w/c/a1151073c8f84696/IQDqdWWUqGCNQIuSVnNw2gc6AVMkB5524FfT7JOV5Sf6Xg8?e=bIfA4V)

---

## 🛠️ Technologies utilisées
- SQL
- Base de données relationnelle
- Fichiers CSV
- Traitements batch

---

## 🧠 Compétences mises en œuvre
- SQL avancé  
- Modélisation relationnelle  
- Intégration de données  
- Historisation des données  
- Qualité et gouvernance des données  
- Automatisation de traitements  
- Traçabilité et audit des flux
