ALTER TABLE packing_items ADD added_at DATETIME2 NOT NULL
    CONSTRAINT DF_packing_items_added_at DEFAULT SYSDATETIME();