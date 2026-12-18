# Moving data from the old monolith database

Not needed for a new kind cluster. Write this down for the day a real database must move.

Old database (one) to new databases (three). Copy the data table by table with `pg_dump --data-only`:

| Old tables | New database |
|---|---|
| `AspNetUsers`, `AspNetRoles`, `AspNetUserRoles`, `AspNetUserClaims`, `AspNetUserLogins`, `AspNetUserTokens`, `AspNetRoleClaims` | `users_db` |
| `ActivityPosts`, `PostApplications`, `Invitations` | `events_db` |
| `Notifications`, `Reviews` | `engagement_db` |

Steps (idea, not tested here):

1. Start the new services once, so the migrations create empty tables.
2. For each group of tables run: `pg_dump --data-only --column-inserts -t '"ActivityPosts"' -t '"PostApplications"' -t '"Invitations"' old_db | psql events_db`. (Quote the table names: they are mixed case.)
3. Reset the identity sequences, for example `SELECT setval(pg_get_serial_sequence('"ActivityPosts"','Id'), (SELECT MAX("Id") FROM "ActivityPosts"));`. Do it for every table with an integer id.
4. The new `OutboxMessages` table and the column `Notifications.SourceKey` start empty.
5. Foreign keys between services no longer exist. `OwnerId`, `ApplicantId`, `SenderId`, `ReceiverId`, `UserId`, `ReviewerId` and `RevieweeId` are plain text columns that hold a user id. Check that every id exists in `AspNetUsers` before you cut over.
6. Old users keep their password hashes, because the Identity tables are copied unchanged. Old login cookies stop working (a new cookie format), so everybody logs in once.
