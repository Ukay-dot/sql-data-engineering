/*
    Schemas separate the layers of the warehouse:
      ref  - reference data maintained by the business (branches, products, codes)
      stg  - raw landing tables and validated staging tables, rebuilt every batch
      dq   - data-quality rules and the rows rejected by them
      dw   - the dimensional model used for reporting
      etl  - batch audit, step logging, reconciliation results and load procedures
      rpt  - reporting views for operations and data-quality monitoring
*/
CREATE SCHEMA ref;
GO
CREATE SCHEMA stg;
GO
CREATE SCHEMA dq;
GO
CREATE SCHEMA dw;
GO
CREATE SCHEMA etl;
GO
CREATE SCHEMA rpt;
GO
