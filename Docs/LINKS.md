# Links that open a file in DevData

```
devdata://open?file=/Users/me/Projects/results.json
```

DevDraw's **Edit in DevData** button sends such a link, and any other program can do the same.

- `file` is the absolute path of a CSV, JSON, JSONC or `.devdraw` file, percent-encoded as UTF-8. A plus sign has to be written as `%2B`.
- A link only opens the file. It cannot change it, run a query or save anything, and it carries nothing but the location. Other parameters are ignored, so that later versions can add some.
- A file that is open already comes to the front. Any other file opens in a new tab.
- If DevData has no access to the file yet, it asks for the folder. Choose the folder of the file or one around it. DevData remembers it and asks only once for each folder.
- Links work on the Mac. The iPhone and iPad app does not take them yet.
