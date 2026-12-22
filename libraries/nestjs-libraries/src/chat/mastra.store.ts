import { PostgresStore } from '@mastra/pg';

// Mastra creates and alters its own tables, so they live in their own Postgres
// schema: `prisma db push` runs on every start and drops whatever it finds in
// `public` that schema.prisma does not declare.
export const pStore = new PostgresStore({
  id: 'postiz-store',
  schemaName: 'mastra',
  connectionString: process.env.DATABASE_URL!,
});
