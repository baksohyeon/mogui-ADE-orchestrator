# Digest baseline writes are atomic and a corrupt baseline no longer stops every tick

The l1-digest baseline is now written to a temporary file in the same directory, flushed, synced and renamed onto `baseline.json`, so an interrupted write leaves the previous baseline in place and no temporary file behind. A baseline that does not parse is moved aside to `baseline.json.corrupt-<UTC timestamp>`, the tick continues from an empty baseline, and the digest carries one alert line naming the moved file.
