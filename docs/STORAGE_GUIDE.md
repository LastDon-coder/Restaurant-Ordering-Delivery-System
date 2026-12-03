# Storage guide (security audit item on file uploads)

The app does not use Supabase Storage today: food photos and logos are stored as image URLs. If you add uploads later,
set it up this way so a bucket never becomes an open door.

1. **Private by default.** Create buckets with "Public bucket" OFF unless the files are meant for everyone (menu photos can be public; documents never).
2. **Policies, not trust.** Storage is protected by RLS on `storage.objects`. Write one policy per action and scope it:
   - insert/update/delete: `bucket_id = 'food-images' and private.can_manage_restaurant(((storage.foldername(name))[1])::bigint)` (folder = restaurant id).
   - select: public bucket, or the same check for a private one.
3. **Limits on the bucket:** file size limit (e.g. 2 MB) and allowed MIME types `image/jpeg, image/png, image/webp`. Never allow `text/html` or `image/svg+xml` from users.
4. **Server-chosen paths.** Build the path as `<restaurant_id>/<uuid>.<ext>`; never use the uploaded file name.
5. **Test it** the same way as the tables: an anonymous user, a customer and another restaurant's owner must all be refused an upload to your folder.
6. **Delete with the row.** When a food item is removed, remove its file in the same action.
