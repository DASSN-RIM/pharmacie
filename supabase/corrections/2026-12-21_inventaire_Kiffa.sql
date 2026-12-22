-- =====================================================================
-- Correction du stock Pharmacie Kiffa (pharmacy_id = 2) d'après l'inventaire
-- physique papier du 21/12/2026 (2 pages, signé). Mêmes règles que NDB :
--   * la quantité du papier fait foi (unités comme le papier)
--   * lots de l'app absents du papier -> 0 (ligne conservée, pas de suppression)
--   * lots absents de l'app -> créés (stock central 0) puis mis dans Kiffa
--   * lignes non tranchées -> NON TRAITÉES ici (voir liste en bas)
-- Sécurité : une seule transaction ; chaque quantité actuelle est comparée à
-- la valeur lue le 22/12/2026 (sinon ARRÊT et rien n'est modifié) ;
-- chaque modification est tracée dans audit_log.
-- Le lot Ansemide 500mg 2410 est commun avec le script NDB : quel que soit
-- l'ordre d'exécution, la fiche n'est créée qu'une fois.
-- =====================================================================

BEGIN;

DO $$
DECLARE
    c        record;
    cur_qty  integer;
    ps_row   record;
    new_id   bigint;
    who      text := 'inventaire Kiffa 21/12/2026 (script)';
    n_upd    integer := 0;
    n_ins    integer := 0;
    n_new    integer := 0;
BEGIN
    -- ---------------------------------------------------------------
    -- 1. Lots existants : (medicine_id, qté actuelle attendue, nouvelle qté)
    --    attendue NULL = aucune ligne Kiffa ne doit exister (elle sera créée)
    -- ---------------------------------------------------------------
    CREATE TEMP TABLE _corr (med_id bigint, expected integer, new_qty integer, ref text) ON COMMIT DROP;
    INSERT INTO _corr VALUES
        -- Lignes du papier, lot présent dans le stock Kiffa
        (  5, 100,  99, 'p1 Amlodipine 10 3898302'),
        (250, 500, 170, 'p1 Fer 100mg inj GHFIE001'),
        (221,  20,  15, 'p1 Uvedose AB LL005 (confirmé dans Excel)'),
        (259,  60,  26, 'p1 Orocal D3 12522625'),
        ( 86,  40,  16, 'p1 Furosemide 40 MU-139'),
        ( 85,  24,  11, 'p1 Exforge 10 25002'),
        ( 36,  50,  43, 'p1 Losar 100 SW48401'),
        (194,  15,  10, 'p1 Tenormine 100 250418'),
        (248, 100, 136, 'p1 Paracetamol 500 510250811 (pl)'),
        (126,  10,  19, 'p1 Pimaro 30 A26989'),
        (127,  20,   8, 'p2 Pimaro 60 A27036B'),
        -- Lignes du papier, lot connu mais absent du stock Kiffa -> création
        (281, NULL, 10, 'p1 Pimaro 60 A35916A (boîtes)'),
        (279, NULL, 60, 'p1 Furosemide 40 HRE024002C (pl)'),
        ( 84, NULL, 46, 'p1 Captopril 50 250353'),
        (214, NULL,  7, 'p1 Coveram 10 2670340001'),
        (107, NULL, 29, 'p1 Anzitor 40 5L04346'),
        (114, NULL, 40, 'p1 Bisoprolol 5 5K00384'),
        (152, NULL, 40, 'p2 Bisoprolol 2,5 A20J1 (écrit A2031)'),
        (145, NULL, 84, 'p2 Amlodipine 5 3900901'),
        ( 40, NULL, 15, 'p2 Omeprazole 20 LOMUC_004'),
        (162, NULL,  5, 'p2 Coveram 10 25199'),
        ( 38, NULL, 35, 'p2 Losar 50 MU-75'),
        (196, NULL, 14, 'p2 Uvedose AB LL002'),
        (  7, NULL, 72, 'p2 Amlodipine 5 AB0207C'),
        -- Stock Kiffa de l'app absent du papier -> 0
        ( 18,  60, 0, 'absent papier : Captopril 50 250185'),
        (215,  15, 0, 'absent papier : Coveram 10 2670340002'),
        ( 93, 100, 0, 'absent papier : Fer inj 250135'),
        ( 28,   1, 0, 'absent papier : Furosemide 40 MU-105'),
        (208,  40, 0, 'absent papier : Ideos 74638'),
        (211,  40, 0, 'absent papier : Orocal 12519455'),
        (223,  70, 0, 'absent papier : Tardyferon 80 T01780'),
        (220, 130, 0, 'absent papier : Tardyferon 80 T01760');

    -- 2. Vérification préalable : rien ne doit avoir bougé depuis la lecture
    FOR c IN SELECT * FROM _corr LOOP
        SELECT qty INTO cur_qty FROM pharmacy_stock WHERE pharmacy_id = 2 AND medicine_id = c.med_id;
        IF c.expected IS NULL THEN
            IF FOUND THEN
                RAISE EXCEPTION 'ARRÊT : ligne Kiffa inattendue pour medicine_id % (%), qté %', c.med_id, c.ref, cur_qty;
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
        ('Captopril 25mg cp B30',       'A23876',  '2029-03-01',  20),
        ('Captopril 25mg cp B30',       'A23862',  '2029-03-01',  28),
        ('Triatec10',                   '246001',  '2027-02-01',  90),
        ('Methyldopa 250mg B/100 PL',   'SP.1053', '2027-05-01', 322),  -- « Aldomet 250 » sur le papier (pl)
        ('Ansemide (furosemide) 500mg', '2410',    '2027-09-01',  48);  -- même lot que « Lasilix 500mg » de NDB

    FOR c IN SELECT * FROM _new LOOP
        -- Lot partagé avec le script NDB (Ansemide 2410) : s'il existe déjà sous le MÊME nom, on le réutilise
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
                jsonb_build_object('name', c.name, 'batch', c.batch, 'qty', 0, 'expiry_date', c.expiry, 'motif', 'lot présent à Kiffa, absent de l''app'),
                who, now());
        INSERT INTO _corr VALUES (new_id, NULL, c.new_qty, 'nouveau lot ' || c.name || ' ' || c.batch);
        n_new := n_new + 1;
    END LOOP;

    -- 4. Application des corrections + trace
    FOR c IN SELECT * FROM _corr LOOP
        SELECT * INTO ps_row FROM pharmacy_stock WHERE pharmacy_id = 2 AND medicine_id = c.med_id;
        IF FOUND THEN
            UPDATE pharmacy_stock SET qty = c.new_qty WHERE id = ps_row.id;
            INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
            VALUES ('pharmacy_stock', 'UPDATE', ps_row.id::text,
                    jsonb_build_object('pharmacy_id', 2, 'medicine_id', c.med_id, 'qty', ps_row.qty),
                    jsonb_build_object('pharmacy_id', 2, 'medicine_id', c.med_id, 'qty', c.new_qty, 'motif', c.ref),
                    who, now());
            n_upd := n_upd + 1;
        ELSE
            INSERT INTO pharmacy_stock (pharmacy_id, medicine_id, qty) VALUES (2, c.med_id, c.new_qty)
            RETURNING id INTO new_id;
            INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
            VALUES ('pharmacy_stock', 'INSERT', new_id::text, NULL,
                    jsonb_build_object('pharmacy_id', 2, 'medicine_id', c.med_id, 'qty', c.new_qty, 'motif', c.ref),
                    who, now());
            n_ins := n_ins + 1;
        END IF;
    END LOOP;

    RAISE NOTICE 'OK : % lignes modifiées, % lignes créées dans Kiffa, % nouveaux lots', n_upd, n_ins, n_new;
END $$;

COMMIT;

-- =====================================================================
-- NON TRAITÉ (à confirmer) :
--   p1 Lasilix 40 MU-139 = 3 — même lot que Furosemide 40 MU-139 (mis à 16) : additionner (19) ?
--   p2 Coveram 5 2570310001 = 22 — lot inexistant dans l'app, date illisible
-- Déjà conformes (aucun changement) : Omeprazole MU-109 = 100, Coveram 10 26067 = 40
-- =====================================================================
