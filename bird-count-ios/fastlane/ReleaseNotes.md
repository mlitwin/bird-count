Changes since v1.0.54-87:

• 4660e74 build
• 03a9dac Fix lost species-row pulses; pulse rows on sync merges
• c869cd4 Close pull ordering race: single-phase numbering + settle horizon
• 83a2ddb CI: bump actions to Node 24 majors (checkout v7, setup-node v7, configure-aws-credentials v6, setup-terraform v4)
• 088a278 CI: drop one-time targeted apply now that dev and prod are migrated
• 5af050f CI: apply module.api before the full apply for the seq migration
• 439cdd2 Move observationNumber counter from ElastiCache Valkey to DynamoDB
• 3efa107 build