-- =====================================================================
-- Correction du stock Pharmacie NDB (pharmacy_id = 1) d'après l'inventaire
-- physique papier du 22/12/2026 (4 pages). Décisions validées :
--   * la quantité du papier fait foi (unités en plaquettes comme le papier)
--   * lots de l'app absents du papier -> 0 (ligne conservée, pas de suppression)
--   * lots absents de l'app -> créés (stock central 0) puis mis dans NDB
--   * lignes illisibles / surchargées -> NON TRAITÉES ici (voir liste en bas)
--
-- Sécurité :
--   * tout est dans UNE transaction : soit tout passe, soit rien
--   * chaque quantité actuelle est comparée à la valeur lue le 22/12/2026 ;
--     si une seule a changé entre-temps, le script s'arrête et annule tout
--   * chaque modification est tracée dans audit_log (ancienne / nouvelle valeur)
-- =====================================================================

BEGIN;

DO $$
DECLARE
    c        record;
    cur_qty  integer;
    ps_row   record;
    new_id   bigint;
    who      text := 'inventaire NDB 22/12/2026 (script)';
    n_upd    integer := 0;
    n_ins    integer := 0;
    n_new    integer := 0;
BEGIN
    -- ---------------------------------------------------------------
    -- 1. Lots existants : (medicine_id, qté actuelle attendue, nouvelle qté)
    --    attendue NULL = aucune ligne NDB ne doit exister (elle sera créée)
    -- ---------------------------------------------------------------
    CREATE TEMP TABLE _corr (med_id bigint, expected integer, new_qty integer, ref text) ON COMMIT DROP;
    INSERT INTO _corr VALUES
        -- Lignes du papier, lot présent dans le stock NDB
        ( 96,  80,  14, 'p2 Omeprazol 20 MU-109 (pl)'),
        ( 97, 300,  22, 'p2 Paracetamol 500 510250811 (pl)'),
        (249,  20,  10, 'p2 Aspegic 100 2508'),
        (234,  10,   8, 'p2 Sintrom 4 2410523'),
        ( 35,   0,  64, 'p2 Losartan 50 ELB05616'),
        ( 54,  50,  47, 'p2+p3 Ramipril 2,5 R0409 (17+30)'),
        (275,  20,  11, 'p2 Exforge 10/160 PH-3977E'),
        ( 46,  30,  22, 'p3 Ramipril 5 R1306'),
        (277,  20,  18, 'p3 Atenolol 50 250415'),
        (245,   0,   2, 'p3 Tardyferon 80 T01581'),
        (274,  10,   6, 'p3 Aprovel 150 HA1687'),
        (261,  30,   5, 'p3 Coveram 10/10 26067'),
        (265,   0,   9, 'p3 Atorvastatin 20 5K03534'),
        (239,  15,  17, 'p3 Hyperium 1 6134665'),
        (114,  36,  12, 'p3 Bisocor 5 5K00384'),
        (262, 250, 122, 'p4 Methyldopa 250 130 (pl)'),
        (259,  70,  27, 'p4 Orocal D3 12522625'),
        (267,  30,  26, 'p4 Bisoprolol 2,5 6D03386'),
        (231,  30,   4, 'p4 Coveram 5 2570310012'),
        ( 32,  20,   5, 'p4 Levothyrox 100 G02PPB'),
        (242,  20,  13, 'p3 Ramipril 10 = Triatec10 R1478 (confirmé dans Excel)'),
        -- Lignes du papier, lot connu mais absent du stock NDB -> création
        ( 48, NULL,  5, 'p2 Ramipril 2,5 24E001'),
        (128, NULL, 12, 'p2 Plavix 75 FA3024'),
        (198, NULL, 15, 'p3 Zyrtec 10 222020'),
        (139, NULL,  8, 'p3 Acfol EJ22614'),
        ( 23, NULL,  4, 'p4 Coveram 5 2570310009'),
        (175, NULL,  1, 'p4 Levothyrox 75 G028JR'),
        (167, NULL, 55, 'p3 Fer inj = Fer 100mg/5ml PHFIE001 (confirmé dans Excel)'),
        -- Stock NDB de l'app absent du papier -> 0
        ( 94,  30, 0, 'absent papier : Anzitor 20 4L01187 (périmé)'),
        ( 14,  19, 0, 'absent papier : Atorvastatin 20 4H00120 (périmé)'),
        (116,  20, 0, 'absent papier : Calcidia CA1123 (périmé)'),
        (119,  50, 0, 'absent papier : Coveram 10/10 25253'),
        (215,  90, 0, 'absent papier : Coveram 10/10 2670340002'),
        ( 85,  24, 0, 'absent papier : Exforge 10/160 25002'),
        ( 27,   5, 0, 'absent papier : Exforge 10/160 A0219U'),
        (238,  10, 0, 'absent papier : Hyperium 1 6131751'),
        ( 31,  16, 0, 'absent papier : Ideose 72474'),
        (240,  68, 0, 'absent papier : Methyldopa 250 B/30 1B0133'),
        ( 40,  60, 0, 'absent papier : Omeprazole 20 LOMUC_004'),
        (211,  50, 0, 'absent papier : Orocal 12519455'),
        (126,  75, 0, 'absent papier : Pimaro 30 A26989'),
        (127,  30, 0, 'absent papier : Pimaro 60 A27036B'),
        ( 53,   1, 0, 'absent papier : Tenormine 50 250418'),
        (209,  10, 0, 'absent papier : Un Alfa 0,5 1549690100'),
        (210,  15, 0, 'absent papier : Un Alfa 1 1571140100'),
        (221,  80, 0, 'absent papier : Uvedose 10000 LL005'),
        ( 55,  32, 0, 'absent papier : Uvedose AB LL004');

    -- 2. Vérification préalable : rien ne doit avoir bougé depuis la lecture
    FOR c IN SELECT * FROM _corr LOOP
        SELECT qty INTO cur_qty FROM pharmacy_stock WHERE pharmacy_id = 1 AND medicine_id = c.med_id;
        IF c.expected IS NULL THEN
            IF FOUND THEN
                RAISE EXCEPTION 'ARRÊT : ligne NDB inattendue pour medicine_id % (%), qté %', c.med_id, c.ref, cur_qty;
            END IF;
            IF NOT EXISTS (SELECT 1 FROM medicines WHERE id = c.med_id) THEN
                RAISE EXCEPTION 'ARRÊT : medicine_id % introuvable (%)', c.med_id, c.ref;
            END IF;
        ELSIF NOT FOUND OR cur_qty IS DISTINCT FROM c.expected THEN
            RAISE EXCEPTION 'ARRÊT : medicine_id % (%) : qté actuelle % au lieu de %', c.med_id, c.ref, cur_qty, c.expected;
        END IF;
    END LOOP;

    -- 3. Lots absents de l'application : création (stock central 0)
    CREATE TEMP TABLE _new (name text, batch text, expiry date, new_qty integer) ON COMMIT DROP;
    INSERT INTO _new VALUES
        ('Lasilix 500mg',     '4PM1C',      '2027-08-01', 71),
        ('Ansemide (furosemide) 500mg', '2410', '2027-09-01',  6),  -- « Lasilix 500mg » sur le papier NDB ; même lot que « Ansemide 500 » de Kiffa
        ('Exforge 5mg/160mg', 'A01KB1',     '2027-11-01',  2),
        ('Coveram 5/5',       '2520310011', '2028-08-01',  9),
        ('Coveram 5/5',       '2570310004', '2028-02-01',  4),
        ('Coveram 5/5',       '2570310010', '2028-08-01',  1);

    FOR c IN SELECT * FROM _new LOOP
        -- Lot partagé avec le script Kiffa (Ansemide 2410) : s'il existe déjà sous le MÊME nom, on le réutilise
        SELECT id INTO new_id FROM medicines WHERE upper(trim(batch)) = upper(c.batch) AND name = c.name LIMIT 1;
        IF FOUND THEN
            INSERT INTO _corr VALUES (new_id, NULL, c.new_qty, 'lot existant ' || c.name || ' ' || c.batch);
            CONTINUE;
        END IF;
        IF EXISTS (SELECT 1 FROM medicines WHERE upper(trim(batch)) = upper(c.batch)) THEN
            RAISE EXCEPTION 'ARRÊT : le lot % existe déjà dans medicines sous un autre nom', c.batch;
        END IF;
        INSERT INTO medicines (name, batch, qty, entry_date, expiry_date, price)
        VALUES (c.name, c.batch, 0, DATE '2026-12-22', c.expiry, 0)
        RETURNING id INTO new_id;
        INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
        VALUES ('medicines', 'INSERT', new_id::text, NULL,
                jsonb_build_object('name', c.name, 'batch', c.batch, 'qty', 0, 'expiry_date', c.expiry, 'motif', 'lot présent à NDB, absent de l''app'),
                who, now());
        INSERT INTO _corr VALUES (new_id, NULL, c.new_qty, 'nouveau lot ' || c.name || ' ' || c.batch);
        n_new := n_new + 1;
    END LOOP;

    -- 4. Application des corrections + trace
    FOR c IN SELECT * FROM _corr LOOP
        SELECT * INTO ps_row FROM pharmacy_stock WHERE pharmacy_id = 1 AND medicine_id = c.med_id;
        IF FOUND THEN
            UPDATE pharmacy_stock SET qty = c.new_qty WHERE id = ps_row.id;
            INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
            VALUES ('pharmacy_stock', 'UPDATE', ps_row.id::text,
                    jsonb_build_object('pharmacy_id', 1, 'medicine_id', c.med_id, 'qty', ps_row.qty),
                    jsonb_build_object('pharmacy_id', 1, 'medicine_id', c.med_id, 'qty', c.new_qty, 'motif', c.ref),
                    who, now());
            n_upd := n_upd + 1;
        ELSE
            INSERT INTO pharmacy_stock (pharmacy_id, medicine_id, qty) VALUES (1, c.med_id, c.new_qty)
            RETURNING id INTO new_id;
            INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
            VALUES ('pharmacy_stock', 'INSERT', new_id::text, NULL,
                    jsonb_build_object('pharmacy_id', 1, 'medicine_id', c.med_id, 'qty', c.new_qty, 'motif', c.ref),
                    who, now());
            n_ins := n_ins + 1;
        END IF;
    END LOOP;

    RAISE NOTICE 'OK : % lignes modifiées, % lignes créées dans NDB, % nouveaux lots', n_upd, n_ins, n_new;
END $$;

COMMIT;

-- =====================================================================
-- NON TRAITÉ (en attente de vérification sur les boîtes) :
--   p2 Amlodipin 10 SW28301 — quantité « 560 » surchargée
--   p2 Ramipril 2,5 24E002 — quantité « 50 » surchargée
--   p3 Ramipril 5 « 24B002 » — lot à confirmer (Excel : « 24E003 » ? inexistant ; 24E002 ou 23E003 ?)
--   p3 Fer inj « PHF1E001 » 90 — lot/date incertains (fer GHFIE001 = 100 laissé tel quel)
--   p4 Furosemide 40 MU-139 — quantité « 61 » surchargée (90 laissé tel quel)
--   p4 Coveram 5 « 257030006 » — un chiffre manque
--   p4 Coveram 5 2570310007 — quantité « 11 » surchargée
-- Déjà conformes (aucun changement) : Pimaro 30 A35852C = 10, Coveram 5/5 2670310002 = 30
-- =====================================================================
