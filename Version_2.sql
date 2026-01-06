/* =========================================================
   VERSION 2 - MULTI-FICHIERS (COPIER / COLLER)
   - Traite plusieurs fichiers CSV d'affilée
   - Skip si déjà traité en SUCCESS
   - Log SUCCESS/ERROR dans dbo.ProcessLog
   ========================================================= */

SET NOCOUNT ON;

/* =========================================================
   A) INITIALISATION MINIMALE (safe)
   ========================================================= */

/* ProcessLog si absent */
IF OBJECT_ID('dbo.ProcessLog', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.ProcessLog (
        LogID INT IDENTITY(1,1) PRIMARY KEY,
        LogDate DATETIME NOT NULL DEFAULT GETDATE(),
        FileName NVARCHAR(50) NOT NULL,
        FileDate DATE NOT NULL,
        ImportedRows INT NOT NULL,
        RejectedRows INT NOT NULL,
        CreatedOffers INT NOT NULL,
        UpdatedOffers INT NOT NULL,
        ClosedPriceChanged INT NOT NULL,
        ClosedMissing INT NOT NULL,
        ClosedStoreClosed INT NOT NULL
    );
END;

/* Colonnes Status/ErrorMessage si absentes */
IF COL_LENGTH('dbo.ProcessLog', 'Status') IS NULL
BEGIN
    ALTER TABLE dbo.ProcessLog
    ADD Status NVARCHAR(20) NOT NULL
        CONSTRAINT DF_ProcessLog_Status DEFAULT 'SUCCESS';
END;

IF COL_LENGTH('dbo.ProcessLog', 'ErrorMessage') IS NULL
BEGIN
    ALTER TABLE dbo.ProcessLog
    ADD ErrorMessage NVARCHAR(4000) NULL;
END;

/* Index unique SUCCESS par fichier/date */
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

/* Index unique offre active */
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

/* Staging si absente */
IF OBJECT_ID('dbo.Staging_Price', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Staging_Price (
        EAN VARCHAR(13),
        StoreNumberID INT,
        RecommendedPrice DECIMAL(10,2),
        AppliedPrice DECIMAL(10,2)
    );
END;


/* =========================================================
   B) PARAMETRES
   ========================================================= */

DECLARE @Folder NVARCHAR(260) = 'C:\Users\remyb\OneDrive\Bureau\Projet_SQL\';

/* Liste des fichiers à traiter (à compléter) */
DECLARE @Files TABLE (
    FileName NVARCHAR(50) NOT NULL,
    FileDate DATE NOT NULL
);

INSERT INTO @Files (FileName, FileDate) VALUES
('DATA20241104', '2024-11-04'),
('DATA20241111', '2024-11-11'),
('DATA20241118', '2024-11-18'),
('DATA20241125', '2024-11-25')

-- ('DATA20241202', '2024-12-02')
;


/* =========================================================
   C) BOUCLE SUR LES FICHIERS
   ========================================================= */

DECLARE @file NVARCHAR(50), @FileDate DATE;

DECLARE file_cursor CURSOR FAST_FORWARD FOR
SELECT FileName, FileDate
FROM @Files
ORDER BY FileDate;

OPEN file_cursor;
FETCH NEXT FROM file_cursor INTO @file, @FileDate;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '========================================';
    PRINT 'Traitement : ' + @file + ' | Date=' + CONVERT(NVARCHAR(10), @FileDate, 120);
    PRINT '========================================';

    /* Compteurs (reset à chaque fichier) */
    DECLARE @ImportedRows INT = 0,
            @RejectedRows INT = 0,
            @CreatedOffers INT = 0,
            @UpdatedOffers INT = 0,
            @ClosedPriceChanged INT = 0,
            @ClosedMissing INT = 0,
            @ClosedStoreClosed INT = 0,
            @AfterClean INT = 0;

    /* Skip si déjà SUCCESS */
    IF EXISTS (
        SELECT 1
        FROM dbo.ProcessLog
        WHERE FileName = @file
          AND FileDate = @FileDate
          AND Status = 'SUCCESS'
    )
    BEGIN
        PRINT 'SKIP : déjà traité en SUCCESS.';
        FETCH NEXT FROM file_cursor INTO @file, @FileDate;
        CONTINUE;
    END;

    BEGIN TRY

        /* =========================================================
           1) IMPORT STAGING
           ========================================================= */
        TRUNCATE TABLE dbo.Staging_Price;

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

        SELECT @ImportedRows = COUNT(*) FROM dbo.Staging_Price;

        /* =========================================================
           2) NETTOYAGE
           ========================================================= */
        DELETE FROM dbo.Staging_Price
        WHERE AppliedPrice <= 0 OR RecommendedPrice <= 0;

        DELETE FROM dbo.Staging_Price
        WHERE AppliedPrice > 1000 OR RecommendedPrice > 1000;

        SELECT @AfterClean = COUNT(*) FROM dbo.Staging_Price;
        SET @RejectedRows = @ImportedRows - @AfterClean;

        /* =========================================================
           3) CREATION NOUVELLES OFFRES
           ========================================================= */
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
        WHERE NOT EXISTS (
            SELECT 1
            FROM dbo.Offer o
            WHERE o.StoreNumberID = sp.StoreNumberID
              AND o.EAN = TRY_CAST(sp.EAN AS bigint)
              AND o.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
        );

        SET @CreatedOffers = @@ROWCOUNT;

        /* =========================================================
           4) MAJ VerifiedDate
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
           5) CAS 1 : PRIX CHANGÉ (clôture + nouvelle offre)
           ========================================================= */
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
              AND CAST(o.PeriodEnd AS date) = @FileDate
        )
        AND NOT EXISTS (
            SELECT 1
            FROM dbo.Offer o2
            WHERE o2.StoreNumberID = sp.StoreNumberID
              AND o2.EAN = TRY_CAST(sp.EAN AS bigint)
              AND o2.PeriodEnd = CAST('9999-12-31T00:00:00' AS datetime)
        );

        /* =========================================================
           6) CAS 2 : ABSENTE DU RELEVE -> clôture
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
           7) CAS 3 : MAGASIN FERME -> clôture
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
           8) LOG SUCCESS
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

        PRINT '? SUCCESS : ' + @file;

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

        PRINT '? ERROR sur ' + @file + ' : ' + @ErrMsg;
    END CATCH;

    FETCH NEXT FROM file_cursor INTO @file, @FileDate;
END;

CLOSE file_cursor;
DEALLOCATE file_cursor;


/* =========================================================
   D) RESULTATS : derniers logs
   ========================================================= */
SELECT TOP 30 *
FROM dbo.ProcessLog
ORDER BY LogID DESC;
