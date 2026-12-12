# Eddylines2

## Supabase setup

The site initializes the Supabase JavaScript client from `index.html`. Noticeboard
posts and ads are stored as JSON objects in the `data` column of the `posts`
table. Attachments are uploaded to the public `photos` storage bucket.

Before hosting, replace `YOUR_ANON_KEY_HERE` in `index.html` with the project's
anon public JWT (`eyJ...`) from the Supabase dashboard. Configure Row Level
Security policies for the `posts` table and storage policies for the `photos`
bucket; access must be restricted by these policies rather than by hiding the
key. The bucket must allow public reads for the public URLs used to display
uploaded images.
