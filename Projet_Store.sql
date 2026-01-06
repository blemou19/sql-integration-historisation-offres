/* =========================================================
   SCRIPT PROJET - VERSION ORGANISÉE
   - 1) INITIALISATION (1 seule fois)
   - 2) PROCESS JOURNALIER (1 fichier)
   - 3) VERIFICATION DES DONNÉES (après process)
   ========================================================= */


/* =========================================================
   1) INITIALISATION (A EXECUTER UNE SEULE FOIS)
   - Création ProcessLog + colonnes Status/ErrorMessage
   - Index unique "1 seul SUCCESS par fichier/date"
   - Index unique "1 seule offre active par (StoreNumberID, EAN)"
   ========================================================= */
/* Création de la table des log */
IF OBJECT_ID('dbo.ProcessLog', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.ProcessLog (
        LogID INT IDENTITY(1,1) PRIMARY KEY,          -- Identifiant auto
        LogDate DATETIME NOT NULL DEFAULT GETDATE(),  -- Date/heure exécution

        FileName NVARCHAR(50) NOT NULL,               -- Nom fichier (ex: DATA20241125)
        FileDate DATE NOT NULL,                       -- Date fichier

        ImportedRows INT NOT NULL,                    -- Lignes importées
        RejectedRows INT NOT NULL,                    -- Lignes rejetées au nettoyage

        CreatedOffers INT NOT NULL,                   -- Offres créées
        UpdatedOffers INT NOT NULL,                   -- Offres mises à jour (VerifiedDate)

        ClosedPriceChanged INT NOT NULL,              -- Offres fermées (prix changé)
        ClosedMissing INT NOT NULL,                   -- Offres fermées (absentes)
        ClosedStoreClosed INT NOT NULL                -- Offres fermées (magasin fermé)
        -- Status/ErrorMessage ajoutées ensuite si besoin
    );
END;

/* Ajout Status si manquant */
IF COL_LENGTH('dbo.ProcessLog', 'Status') IS NULL
BEGIN
    ALTER TABLE dbo.ProcessLog
    ADD Status NVARCHAR(20) NOT NULL
        CONSTRAINT DF_ProcessLog_Status DEFAULT 'SUCCESS';
END;

/* Ajout ErrorMessage si manquant */
IF COL_LENGTH('dbo.ProcessLog', 'ErrorMessage') IS NULL
BEGIN
    ALTER TABLE dbo.ProcessLog
    ADD ErrorMessage NVARCHAR(4000) NULL;
END;

/* Index : 1 seul SUCCESS par (FileName, FileDate) */
IF NOT EXISTS (
    SELECT 1
    FROM sys.indexes
    WHERE name = 'UX_ProcessLog_Success_FileDate'
      AND object_id = OBJECT_ID('dbo.ProcessLog')
)
BEGIN
    CREATE UNIQUE INDEX UX_ProcessLog_Success_FileDate
    ON dbo.ProcessLog (FileName, FileDate)
    WHERE Status = 'SUCCESS';
END;

/* Index : 1 seule offre active par (StoreNumberID, EAN) */
IF NOT EXISTS (
    SELECT 1
    FROM sys.indexes
    WHERE name = 'UX_Offer_Active'
      AND object_id = OBJECT_ID('dbo.Offer')
)
BEGIN
    CREATE UNIQUE INDEX UX_Offer_Active
    ON dbo.Offer (StoreNumberID, EAN)
    WHERE PeriodEnd = '9999-12-31T00:00:00';
END;



/* =========================================================
   2) PROCESS JOURNALIER (A EXECUTER POUR CHAQUE FICHIER)
   - Mettre à jour @file + @FileDate
   ========================================================= */

DECLARE @file NVARCHAR(50) = 'DATA20241125';
DECLARE @FileDate DATE = '2024-11-25';               -- DOIT correspondre au fichier
DECLARE @Folder NVARCHAR(260) = 'C:\Users\remyb\OneDrive\Bureau\Projet_SQL\';

/* Compteurs log (déclarés AVANT TRY/CATCH) */
DECLARE @ImportedRows INT = 0,
        @RejectedRows INT = 0,
        @CreatedOffers INT = 0,
        @UpdatedOffers INT = 0,
        @ClosedPriceChanged INT = 0,
        @ClosedMissing INT = 0,
        @ClosedStoreClosed INT = 0,
        @AfterClean INT = 0;
SELECT
    @ImportedRows     AS ImportedRows,        -- Nombre de lignes importées depuis le CSV
    @AfterClean       AS RowsAfterCleaning,   -- Nombre de lignes après nettoyage
    @RejectedRows     AS RejectedRows          -- Nombre de lignes supprimées
;


/* Sécurité : empêcher retraitement du même fichier/date en SUCCESS */
IF EXISTS (
    SELECT 1
    FROM dbo.ProcessLog
    WHERE FileName = @file
      AND FileDate = @FileDate
      AND Status = 'SUCCESS'
)
BEGIN
    PRINT '⚠️ Fichier déjà traité en SUCCESS : arrêt.';
    RETURN;
END;


BEGIN TRY

    /* =========================================================
       2.1) STAGING : création + import du CSV
       ========================================================= */

    IF OBJECT_ID('dbo.Staging_Price', 'U') IS NULL
    BEGIN
        CREATE TABLE dbo.Staging_Price (
            EAN VARCHAR(13),
            StoreNumberID INT,
            RecommendedPrice DECIMAL(10,2),
            AppliedPrice DECIMAL(10,2)
        );
    END;

    TRUNCATE TABLE dbo.Staging_Price;

    /* Import CSV */
    DECLARE @sql NVARCHAR(MAX) =
    N'BULK INSERT dbo.Staging_Price
      FROM ''' + @Folder + @file + N'.csv''
      WITH (
          FIRSTROW = 2,
          FIELDTERMINATOR = '';'',
          ROWTERMINATOR = ''0x0d0a'',
          TABLOCK
      );';

    EXEC sys.sp_executesql @sql;

    /* Nombre lignes importées */
    SELECT @ImportedRows = COUNT(*) FROM dbo.Staging_Price;


    /* =========================================================
       2.2) Nettoyage des données (prix aberrants)
       ========================================================= */

    DELETE FROM dbo.Staging_Price
    WHERE AppliedPrice <= 0 OR RecommendedPrice <= 0;

    DELETE FROM dbo.Staging_Price
    WHERE AppliedPrice > 1000 OR RecommendedPrice > 1000;

    SELECT @AfterClean = COUNT(*) FROM dbo.Staging_Price;
    SET @RejectedRows = @ImportedRows - @AfterClean;


	
	
	
    /* =========================================================
       2.3) Offres : création nouvelles offres (EAN+Store inconnus en actif)
       ========================================================= */

    INSERT INTO dbo.Offer (
        NumberID, StoreNumberID, StoreDescription, EAN, ItemDescription,
        PeriodStart, PeriodEnd, Price, VerifiedDate, StockShortageDate
    )
    SELECT
        ROW_NUMBER() OVER (ORDER BY sp.EAN, sp.StoreNumberID)
        + ISNULL((SELECT MAX(NumberID) FROM dbo.Offer), 0) AS NumberID,

        sp.StoreNumberID,
        s.description AS StoreDescription,
        TRY_CAST(sp.EAN AS bigint) AS EAN,
        ei.ItemDescription,

        CAST(@FileDate AS datetime) AS PeriodStart,
        CAST('9999-12-31T00:00:00' AS datetime) AS PeriodEnd,  -- active

        CAST(sp.AppliedPrice AS money) AS Price,
        CAST(@FileDate AS datetime) AS VerifiedDate,
        NULL
    FROM dbo.Staging_Price sp
    JOIN dbo.Store s
      ON s.numberid = sp.StoreNumberID
    LEFT JOIN dbo.EANItem ei
      ON ei.EAN = TRY_CAST(sp.EAN AS bigint)
    WHERE NOT EXISTS (
        SELECT 1
        FROM dbo.Offer o
        WHERE o.EAN = TRY_CAST(sp.EAN AS bigint)
          AND o.StoreNumberID = sp.StoreNumberID
          AND o.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
    );

    SET @CreatedOffers = @@ROWCOUNT;

	select * from  dbo.Offer

    /* =========================================================
       2.4) Offres : mise à jour VerifiedDate (offres actives présentes)
       ========================================================= */

    UPDATE o
    SET o.VerifiedDate = CAST(@FileDate AS datetime)
    FROM dbo.Offer o
    JOIN dbo.Staging_Price sp
      ON o.StoreNumberID = sp.StoreNumberID
     AND o.EAN = TRY_CAST(sp.EAN AS bigint)
    WHERE o.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime);

    SET @UpdatedOffers = @@ROWCOUNT;


    /* =========================================================
       2.5) Cas 1 : prix changé -> clôturer puis créer nouvelle offre
       ========================================================= */

    /* Clôture ancienne offre active si prix différent */
    UPDATE o
    SET o.PeriodEnd = CAST(@FileDate AS datetime)
    FROM dbo.Offer o
    JOIN dbo.Staging_Price sp
      ON o.StoreNumberID = sp.StoreNumberID
     AND o.EAN = TRY_CAST(sp.EAN AS bigint)
    WHERE o.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
      AND o.Price IS NOT NULL
      AND o.Price <> CAST(sp.AppliedPrice AS money);

    SET @ClosedPriceChanged = @@ROWCOUNT;

SELECT
    StoreNumberID,
    EAN,
    Price,
    VerifiedDate,
    PeriodEnd
FROM dbo.Offer
WHERE PeriodEnd = '9999-12-31'
ORDER BY VerifiedDate DESC;


    /* Création de la nouvelle offre active avec nouveau prix */
    INSERT INTO dbo.Offer (
        NumberID, StoreNumberID, StoreDescription, EAN, ItemDescription,
        PeriodStart, PeriodEnd, Price, VerifiedDate, StockShortageDate
    )
    SELECT
        ROW_NUMBER() OVER (ORDER BY sp.EAN, sp.StoreNumberID)
        + ISNULL((SELECT MAX(NumberID) FROM dbo.Offer), 0) AS NumberID,

        sp.StoreNumberID,
        s.description,
        TRY_CAST(sp.EAN AS bigint),
        ei.ItemDescription,

        CAST(@FileDate AS datetime),
        CAST('9999-12-31T00:00:00' AS datetime),

        CAST(sp.AppliedPrice AS money),
        CAST(@FileDate AS datetime),
        NULL
    FROM dbo.Staging_Price sp
    JOIN dbo.Store s
      ON s.numberid = sp.StoreNumberID
    LEFT JOIN dbo.EANItem ei
      ON ei.EAN = TRY_CAST(sp.EAN AS bigint)
    WHERE EXISTS (
        SELECT 1
        FROM dbo.Offer o
        WHERE o.StoreNumberID = sp.StoreNumberID
          AND o.EAN = TRY_CAST(sp.EAN AS bigint)
          AND CAST(o.PeriodEnd AS date) = @FileDate   -- clôturée aujourd'hui
    )
    AND NOT EXISTS (
        SELECT 1
        FROM dbo.Offer o2
        WHERE o2.StoreNumberID = sp.StoreNumberID
          AND o2.EAN = TRY_CAST(sp.EAN AS bigint)
          AND o2.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
    );


    /* =========================================================
       2.6) Cas 2 : absente du relevé -> clôturer
       ========================================================= */

    UPDATE o
    SET o.PeriodEnd = CAST(@FileDate AS datetime)
    FROM dbo.Offer o
    WHERE o.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
      AND NOT EXISTS (
          SELECT 1
          FROM dbo.Staging_Price sp
          WHERE sp.StoreNumberID = o.StoreNumberID
            AND TRY_CAST(sp.EAN AS bigint) = o.EAN
      );

    SET @ClosedMissing = @@ROWCOUNT;


    /* =========================================================
       2.7) Cas 3 : magasin fermé -> clôturer
       ========================================================= */

    UPDATE o
    SET o.PeriodEnd = CAST(@FileDate AS datetime)
    FROM dbo.Offer o
    JOIN dbo.Store s
      ON s.numberid = o.StoreNumberID
    WHERE o.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
      AND s.closingdate IS NOT NULL
      AND s.closingdate <= @FileDate;

    SET @ClosedStoreClosed = @@ROWCOUNT;


    /* =========================================================
       2.8) Log SUCCESS
       ========================================================= */

    INSERT INTO dbo.ProcessLog (
        FileName, FileDate,
        ImportedRows, RejectedRows,
        CreatedOffers, UpdatedOffers,
        ClosedPriceChanged, ClosedMissing, ClosedStoreClosed,
        Status, ErrorMessage
    )
    VALUES (
        @file, @FileDate,
        @ImportedRows, @RejectedRows,
        @CreatedOffers, @UpdatedOffers,
        @ClosedPriceChanged, @ClosedMissing, @ClosedStoreClosed,
        'SUCCESS', NULL
    );

END TRY
BEGIN CATCH

    DECLARE @ErrMsg NVARCHAR(4000) = ERROR_MESSAGE();

    INSERT INTO dbo.ProcessLog (
        FileName, FileDate,
        ImportedRows, RejectedRows,
        CreatedOffers, UpdatedOffers,
        ClosedPriceChanged, ClosedMissing, ClosedStoreClosed,
        Status, ErrorMessage
    )
    VALUES (
        @file, @FileDate,
        ISNULL(@ImportedRows, 0), ISNULL(@RejectedRows, 0),
        ISNULL(@CreatedOffers, 0), ISNULL(@UpdatedOffers, 0),
        ISNULL(@ClosedPriceChanged, 0), ISNULL(@ClosedMissing, 0), ISNULL(@ClosedStoreClosed, 0),
        'ERROR', @ErrMsg
    );

    SELECT 'ERROR' AS Status, @ErrMsg AS ErrorMessage;

END CATCH;



/* =========================================================
   3) VERIFICATION DES DONNÉES (A EXECUTER APRES PROCESS)
   - Attendu : 0 ligne pour les contrôles A à F
   ========================================================= */
DECLARE @FileDate date = '2024-11-25';
/* A) Doublons d’offres actives (attendu : 0 ligne) */
SELECT StoreNumberID, EAN, COUNT(*) AS NbOffresActives
FROM dbo.Offer
WHERE PeriodEnd = '9999-12-31T00:00:00'
GROUP BY StoreNumberID, EAN
HAVING COUNT(*) > 1;

/* B) VerifiedDate incorrect (attendu : 0 ligne) */
SELECT o.StoreNumberID, o.EAN, o.VerifiedDate, sp.AppliedPrice
FROM dbo.Offer o
JOIN dbo.Staging_Price sp
  ON sp.StoreNumberID = o.StoreNumberID
 AND TRY_CAST(sp.EAN AS bigint) = o.EAN
WHERE o.PeriodEnd = '9999-12-31T00:00:00'
  AND (o.VerifiedDate IS NULL OR CAST(o.VerifiedDate AS date) <> @FileDate);

/* C) Prix aberrants en actif (attendu : 0 ligne) */
SELECT StoreNumberID, EAN, Price, PeriodStart, PeriodEnd, VerifiedDate
FROM dbo.Offer
WHERE PeriodEnd = '9999-12-31T00:00:00'
  AND (Price IS NULL OR Price <= 0 OR Price > 1000);

/* D) Prix changé mal historisé (attendu : 0 ligne) */
SELECT
    old.StoreNumberID,
    old.EAN,
    old.Price AS OldPrice,
    sp.AppliedPrice AS NewPriceInStaging,
    old.PeriodEnd AS OldClosedAt,
    newo.Price AS NewActivePrice
FROM dbo.Offer old
JOIN dbo.Staging_Price sp
  ON sp.StoreNumberID = old.StoreNumberID
 AND TRY_CAST(sp.EAN AS bigint) = old.EAN
LEFT JOIN dbo.Offer newo
  ON newo.StoreNumberID = old.StoreNumberID
 AND newo.EAN = old.EAN
 AND newo.PeriodEnd = '9999-12-31T00:00:00'
WHERE CAST(old.PeriodEnd AS date) = @FileDate
  AND old.Price <> CAST(sp.AppliedPrice AS money)
  AND (newo.NumberID IS NULL OR newo.Price <> CAST(sp.AppliedPrice AS money));

/* E) Offres actives absentes du relevé (attendu : 0 ligne) */
SELECT o.StoreNumberID, o.EAN, o.Price, o.VerifiedDate, o.PeriodStart, o.PeriodEnd
FROM dbo.Offer o
WHERE o.PeriodEnd = '9999-12-31T00:00:00'
  AND NOT EXISTS (
      SELECT 1
      FROM dbo.Staging_Price sp
      WHERE sp.StoreNumberID = o.StoreNumberID
        AND TRY_CAST(sp.EAN AS bigint) = o.EAN
  );

/* F) Magasin fermé mais offre active (attendu : 0 ligne) */
SELECT o.StoreNumberID, o.EAN, s.closingdate, o.PeriodEnd
FROM dbo.Offer o
JOIN dbo.Store s
  ON s.numberid = o.StoreNumberID
WHERE o.PeriodEnd = '9999-12-31T00:00:00'
  AND s.closingdate IS NOT NULL
  AND s.closingdate <= @FileDate;

/* G) Résumé (informatif) */
SELECT
    (SELECT COUNT(*) FROM dbo.Staging_Price) AS StagingRowsAfterClean,
    (SELECT COUNT(*) FROM dbo.Offer WHERE CAST(PeriodStart AS date) = @FileDate) AS OffersStartedToday,
    (SELECT COUNT(*) FROM dbo.Offer WHERE CAST(PeriodEnd AS date) = @FileDate) AS OffersClosedToday,
    (SELECT COUNT(*) FROM dbo.Offer WHERE PeriodEnd = '9999-12-31T00:00:00') AS ActiveOffersNow;
select * from dbo.ProcessLog

  -- mets ici la date du fichier traité

SELECT TOP 50
    o.StoreNumberID,
    o.EAN,
    o.Price,
    o.VerifiedDate,
    o.PeriodEnd
FROM dbo.Offer o
JOIN dbo.Staging_Price sp
  ON sp.StoreNumberID = o.StoreNumberID
 AND TRY_CAST(sp.EAN AS bigint) = o.EAN
WHERE o.PeriodEnd = DATETIMEFROMPARTS(9999,12,31,0,0,0,0)  -- offres actives
ORDER BY o.VerifiedDate DESC;

