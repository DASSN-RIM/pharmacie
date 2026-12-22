-- =====================================================================
-- Compléments d'inventaire NDB (pharmacy_id 1) et Kiffa (pharmacy_id 2)
-- Lignes du papier mises en attente le 22/12/2026, puis confirmées par
-- l'utilisateur (« ce sont les bonnes valeurs »).
-- Mêmes sécurités que les scripts précédents : une seule transaction,
-- vérification des quantités lues le 22/12/2026, trace dans audit_log.
-- =====================================================================

BEGIN;

DO $$
DECLARE
    c        record;
    cur_qty  integer;
    ps_row   record;
    new_id   bigint;
    who      text := 'inventaire compléments 22/12/2026 (script)';
    n_upd    integer := 0;
    n_ins    integer := 0;
    n_new    integer := 0;
BEGIN
    -- (pharmacie, medicine_id, qté actuelle attendue (NULL = pas de ligne), nouvelle qté, motif)
    CREATE TEMP TABLE _corr (ph integer, med_id bigint, expected integer, new_qty integer, ref text) ON COMMIT DROP;
    INSERT INTO _corr VALUES
        (1,  86,   90,  61, 'NDB p4 Furosemide 40 MU-139'),
        (1, 250,  100,  90, 'NDB p3 Fer inj « PHF1E001 » = GHFIE001'),
        (1,   8, NULL, 560, 'NDB p2 Amlodipin 10 SW28301 (pl)'),
        (1, 203, NULL,  50, 'NDB p3 Ramipril 2,5 24E002'),
        (1, 185, NULL,   3, 'NDB p3 Ramipril 5 « 24B002 » = 24E002 (03/2028)'),
        (2,  86,   16,  19, 'Kiffa p1 Furosemide 40 MU-139 16 + Lasilix 40 MU-139 3');

    FOR c IN SELECT * FROM _corr LOOP
        SELECT qty INTO cur_qty FROM pharmacy_stock WHERE pharmacy_id = c.ph AND medicine_id = c.med_id;
        IF c.expected IS NULL THEN
            IF FOUND THEN
                RAISE EXCEPTION 'ARRÊT : ligne inattendue pharmacie % medicine_id % (%), qté %', c.ph, c.med_id, c.ref, cur_qty;
            END IF;
            IF NOT EXISTS (SELECT 1 FROM medicines WHERE id = c.med_id) THEN
                RAISE EXCEPTION 'ARRÊT : medicine_id % introuvable (%)', c.med_id, c.ref;
            END IF;
        ELSIF NOT FOUND OR cur_qty IS DISTINCT FROM c.expected THEN
            RAISE EXCEPTION 'ARRÊT : pharmacie % medicine_id % (%) : qté actuelle % au lieu de %', c.ph, c.med_id, c.ref, cur_qty, c.expected;
        END IF;
    END LOOP;

    -- Lots absents de l'application : création (stock central 0)
    CREATE TEMP TABLE _new (ph integer, name text, batch text, expiry date, new_qty integer) ON COMMIT DROP;
    INSERT INTO _new VALUES
        (1, 'Coveram 5/5', '2570310007', '2028-05-01', 11),
        (1, 'Coveram 5/5', '2570310006', '2028-05-01',  1),   -- écrit « 257030006 » (un chiffre manquant)
        (2, 'Coveram 5/5', '2570310001', '2027-01-01', 22);

    FOR c IN SELECT * FROM _new LOOP
        IF EXISTS (SELECT 1 FROM medicines WHERE upper(trim(batch)) = upper(c.batch)) THEN
            RAISE EXCEPTION 'ARRÊT : le lot % existe déjà dans medicines', c.batch;
        END IF;
        INSERT INTO medicines (name, batch, qty, entry_date, expiry_date, price)
        VALUES (c.name, c.batch, 0, DATE '2026-12-22', c.expiry, 0)
        RETURNING id INTO new_id;
        INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
        VALUES ('medicines', 'INSERT', new_id::text, NULL,
                jsonb_build_object('name', c.name, 'batch', c.batch, 'qty', 0, 'expiry_date', c.expiry, 'motif', 'lot présent en pharmacie, absent de l''app'),
                who, now());
        INSERT INTO _corr VALUES (c.ph, new_id, NULL, c.new_qty, 'nouveau lot ' || c.name || ' ' || c.batch);
        n_new := n_new + 1;
    END LOOP;

    FOR c IN SELECT * FROM _corr LOOP
        SELECT * INTO ps_row FROM pharmacy_stock WHERE pharmacy_id = c.ph AND medicine_id = c.med_id;
        IF FOUND THEN
            UPDATE pharmacy_stock SET qty = c.new_qty WHERE id = ps_row.id;
            INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
            VALUES ('pharmacy_stock', 'UPDATE', ps_row.id::text,
                    jsonb_build_object('pharmacy_id', c.ph, 'medicine_id', c.med_id, 'qty', ps_row.qty),
                    jsonb_build_object('pharmacy_id', c.ph, 'medicine_id', c.med_id, 'qty', c.new_qty, 'motif', c.ref),
                    who, now());
            n_upd := n_upd + 1;
        ELSE
            INSERT INTO pharmacy_stock (pharmacy_id, medicine_id, qty) VALUES (c.ph, c.med_id, c.new_qty)
            RETURNING id INTO new_id;
            INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data, changed_by_email, changed_at)
            VALUES ('pharmacy_stock', 'INSERT', new_id::text, NULL,
                    jsonb_build_object('pharmacy_id', c.ph, 'medicine_id', c.med_id, 'qty', c.new_qty, 'motif', c.ref),
                    who, now());
            n_ins := n_ins + 1;
        END IF;
    END LOOP;

    RAISE NOTICE 'OK : % lignes modifiées, % lignes créées, % nouveaux lots', n_upd, n_ins, n_new;
END $$;

COMMIT;
