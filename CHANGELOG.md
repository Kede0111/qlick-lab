# Changelog

## 0.2.7 — lab scans, the Frontier's keys, faster from photograph to photograph

- **Lab scans**: a TIFF or JPEG scanned by a lab is retouched as the finished picture it is, without being developed
  again, or developed on film as any other photograph: Treat As says which, at import or at any time, for one
  photograph or several. At import the lab sorts a mixed folder by itself, RAWs, photographs exported from another
  program, and scans in colour or in black and white, and says how many of each. For a scan, Develop then shows only
  what suits a print: the Frontier’s keys (C, M, Y and density), warmth and tint, exposure (the density key without its clicks) and tone, a curve for all
  channels or each one, the colour mixer, spotting, dodge and burn. Recipes, films and pasted edits leave its
  development out. Left at 0, the file is exactly the lab's. Settings found for one scan are saved under a name
  (Preset, at the top of the panel) and applied to the whole roll at once. Black Point and White Point are read
  automatically or with an eyedropper: the automatic black is the film’s edge, whose bare base is the least the
  negative can hold, so a scan the lab lightened finds its density and a neutral black again. A black and white scan
  is in pure greys, on screen as in the export: no colour can be set on it, and the Frontier keeps its density alone.
- **A curve in Develop**, for all channels or each one: on the scene, before the film, or on the print, once it's
  made. Both can be set at once, and are kept by the edits, the recipes, the presets and Copy Edits.
- **The Frontier's keys in Develop**, at the head of the panel, for any photograph on any film: C, M, Y and Density, a click
  at a time, on the finished print, last of all, exactly as on a lab's scan of it. With Frontier Scan in place of a paper,
  they are the scanner's own keys. On black and white film, density alone. Match camera brightness no longer takes back
  what the density key does.
- **The numeric keypad as the Frontier's board**: an icon by Frontier in Develop, or Develop › Frontier Keypad
  (⌥⌘K), gives the keypad to the Frontier's keys, laid as on the scanner: 7 8 9 less cyan, magenta and yellow, 4 5 6 more,
  1 and 3 less and more density, 2 back to neutral, 0 and Enter by three clicks; * straightens the photograph, and −
  gives a RAW its auto white balance. Held, a key goes on, one step to undo. Off, and everywhere but Develop, the keypad
  rates as before. Settings › Frontier draws the keypad to change what each key presses: nothing, one thing or several at
  once, and the same on as many keys as you like. Num Lock alone turns it on and off, or any single key chosen there,
  and a red lamp in the title bar says it's on; in the rooms where the keypad rates, the lamp is an outline.
- **Film Edges** crops a scan to its photograph, by its edges: the camera's gate against the black of the film, or the
  scanner's mask, each side found on its own as a line, never by an average. The photograph is straightened on its film at
  the same time, a side too dark to be seen is placed from the three others, and a scan with no edge to be sure of is left
  as it is. In the crop tool (F), with a margin to set; Develop › Crop to Film Edges for the photographs chosen; Film Edges in
  Apply for a whole roll; and / on the Frontier's keypad. For lab scans alone. Turned off, at any time, the crop there was before
  comes back. An angle or a ratio already chosen stays, and straightening then never brings the borders back.
  Some scanners' masks are open in the middle of a side and let their light over the photograph there: the crop goes past it.
  Applied again to photographs already cut, it finds their edges again, but for those cropped by hand since.
- **Every photograph chosen is changed**, however many they are. A recipe, Apply, Treat As or Film Edges asked for while
  another is still under way waits for its turn instead of ending it half way; Stop alone ends them. They go on while a photograph
  is being cropped, which gets its own once that's done. Photographs not read yet, in a large Box just opened or on a
  network share, are read first, and a share slow to answer is asked again. Quitting meanwhile asks first.
- **Apply after Reset Edits** is nearly immediate on a lab's scans, on a network share too: what was read on each picture (its film's
  edges, its points, its lean) is kept, and a photograph that has nothing to change isn't written again. Its progress
  shows from the click.
- **A photograph opened during Apply** goes before all the others, and is developed with what was chosen, not first without it.
  What's changed by hand on it meanwhile stays.
- The Frontier's keys on screen lie as on its board, with its colours, and density's row has −3D, N and +3D.
  Settings › Frontier has the classic black and white keys too.
- **Apply, one window for everything applied to several photographs**: right-click them in the contact sheet, the
  library or Develop, then Apply (⇧⌘Y). They lie on a strip of film at the top, developed there as they'd be left
  before anything is written. Under it, everything in sight: the recipes, the papers and the films on their shelves,
  the one chosen ringed in red pencil; then each setting with its choices side by side: every white balance of Develop
  (As Shot, Auto, Daylight, Tungsten, Film Light), exposure as shot, auto or matched to the camera's, saved grain and
  halation; for a lab's scans, Tones (each one's own black and white points) and the saved presets; Crop, each one
  straightened by its own lines, and a scan cut to its film's edges; and the edits copied or from the photograph before. What
  isn't chosen stays as it is. One undo puts everything back.
- **Walking from photograph to photograph** develops nothing any more: a photograph whose preview is kept shows it at once, its
  histogram too, and is developed when it's rested on, or as soon as it's touched (a setting, a zoom, the crop). R, ⌘R, Y or
  the test strip asked for before then wait for it instead of being lost. The picture was developed again each time, for the same result, which
  kept the Mac busy and the next photographs waiting.
- **More previews are kept**: a quarter of the room given to them in Settings › Upkeep, 2 GB at least, in place of a
  twentieth; about 1,700 photographs at 10 GB, in place of 350. In a folder larger than that, the ones built are those around the photograph
  open: before, the last ones built pushed out the nearest. The proxies already made stay until the previews need their room.
- Undoing a change made to several photographs (Apply, a recipe, Reset Edits…) takes back that change alone: what was edited
  on one of them since stays. Before, the photograph went back whole to what it was before the change.
- A change to several photographs writes nothing beside those it has nothing for.
- **Develop's film strip is a film**: the photographs lie on a roll of 35 mm film, perforations, frame numbers and names
  on its edges, drawn as the contact sheet is set (Realistic or Normal). It winds on to each photograph opened, which the
  red pencil boxes as on the contact sheet, in place of the line under it. The Apply window's strip follows the same setting.
- The right-click menus are shorter: Apply Recipe and More Edits are gone, all they held is in Apply. The menu bar keeps
  its commands and their shortcuts.
- **Lab scans in the library**: a Box that holds nothing else shows a strip of developed film on its own. The Filters
  and the Smart Rolls choose by Image Type: lab scan, RAW, or any other image.

## 0.2.6 — annotations, test strip, a lighter screen

- **Highlights and Shadows** act by regions of the scene instead of pixel by pixel: the texture keeps its contrast
  and no halo forms along an edge. Photographs already developed with these sliders change a little.
- **Frontier Scan**, chosen in place of a paper, scans the negative as a minilab does: the operator's C, M, Y and
  D keys, contrast, highlights, shadows and HyperTone. Slides are scanned as they are.
- **Keep to Edges**: a brush stroke follows the tones it was painted over, at every zoom as in the export.
- **Nothing is lost**: Save Catalog As and New Catalog never erase a catalogue; changes to a catalogue that can't
  be written are said and tried again; edits over 1 MB are read back; imports bring their .qlick edits along; a
  photograph whose edits can't be read isn't exported without them; New Version keeps the recipe, marks and words; a
  photograph that couldn't be deleted keeps its place in its Boxes.
- **Backups see the edits**: a DNG's modification date follows the edits written into it.
- **A lighter screen**: explanations are in the tooltips, the zoom is only under the photograph, the crop's angle only
  under its dial (click the figure to type it), and what the lab prepares in the background is one line. The film
  strip's names are clear of its scrollbar, quiet greys are easier to read, and figures are written the English way.
- **Menus in the lab's order**: Library sorts, Develop develops (with the films, the papers and the recipes), View
  moves around; the Lab and Photo menus are gone. **⌘S exports** (⇧⌘E still does), ⇧⌘S makes a new recipe, and Save
  Preview has no key. The other keys, and those you changed, stay the same. One word for each thing: a Version, Reset
  Edits, Remove (out of the catalogue), Delete (off the disk).
- **Small crosses** mark the corners of the photograph, in place of the dashes.
- **Vertical strips**: on the contact sheet and in Print, the strips can run from top to bottom, for photographs taken
  upright. They read down one strip, then down the next, and the arrows follow. Names under the frame are back on the film.
- **In a small window**: the film strip and the histogram fold by themselves and leave the room to the settings (⌥⌘F, or a
  click on Histogram, opens them), and the bars close up instead of being cut, in every room.
- **Import in three blocks**, From, To and With, what is rarely changed folded with its value in sight. The foot counts what is
  really taken and says why the rest stays behind; a checked photograph already in the destination is marked "Already there".
- **An import you can watch**: in the Film Lab, each photograph comes up on the film as a negative, then as a print on the
  contact sheet, one after the other. The copying goes at full speed and doesn't wait for it: once it's over, the bar says so
  and opens the contact sheet, while the film goes on.
- **Two film designs in the contact sheet**: Realistic, with the maker's print and true perforations, or Normal, black and
  plain as before. The film button chooses; Print has the same choice.
- **Print exposure in one place**: always first in Tone, in stops. The curve's middle handle and Enlarger's row set the
  same value, in the same stops.
- **Test strip**: a button in Develop's toolbar prints the photograph in bands, each with more of the enlarger's time than
  the one before, a stop, a half or a quarter apart. A click on the right band sets Print exposure.
- **Annotate** (⌥⌘9), a tool of Develop and of the contact sheet: draw with the mouse or a pen on the photograph open,
  or on the strips themselves. A drawing made on one shows on the other. Pencil, brush and eraser in red, white or black;
  words written in wax capitals; and elements drawn by hand: 14 arrows, lines, rectangles, rings, crosses, blocks,
  scribbles and stars. An element is as large as it's drawn, where it's drawn; it shows under the pointer before it's
  laid, and a click lays the last one again (⌥-click, round the whole photograph). What was just laid stays selected, to
  stretch, turn, move, or change its ink, thickness or version (N). ⌘D, ⌘C and ⌘V copy it, from one photograph to
  another. View › Annotations, or the toolbar's button in Develop, hides the drawings; they never change a pick, a
  reject or a star.
  Print leaves it out unless Add annotations is on.
- **Stocks and recipes** show their film's cartridge, and the paper or print film it's printed on.
- **Imports onto exFAT disks and some shares** work again: every copy onto them failed. Nothing is ever written over.
- **A film loaded on several photographs**: slides come out positive instead of inverted.
- **Thumbnails** show at once on coming back to the contact sheet, and **As Shot** shows the camera's own balance, as
  the export has it (#29).

## 0.2.5 — dodge and burn, spotting

- **Dodge & Burn**, first in the Emulsion tab, works as at the enlarger: brush, wand, gradient and card masks, each
  giving more or less light and a harder or softer grade. Option held turns the brush to rub out; let go, it paints
  again. Each stroke keeps the width it was painted at; O shows what a mask covers.
- **Spotting**: Heal mends a speck, a hair or a wire by copying from a nearby place that looks the same and
  blending it in, grain and all; Spot does the same from a source you carry by hand.
- **As Shot white balance**: the preview now matches the exported file (#26, #29).
- **A star rating on a DNG is instant again**: the photograph keeps its thumbnails and previews instead of being
  developed again, and going back to it no longer shows the embedded JPEG first (#28).
- **A recipe applied to several photographs** reaches the one open in Develop too, and the open photograph no
  longer loses its edits when it is read while the lab writes into its DNG.
- **Blacks** lift the deepest shadows with neutral light instead of turning them blue or magenta.
- **Tone** works on the scene or on the print; the switch picks which one shows.
- **Crop**: the photograph keeps clear of the floating Adjustments panel.

## 0.2.4 — photographs on a network share, tone on the print

- **Photographs on a NAS or a Samba share** open without crashing: a share's large file numbers no longer stop
  the reading of a DNG (#24). Folders on a share open without holding the window, are listed in one pass, and the
  photograph you open goes before everything else in the background; proxies are made only around it, and the
  rest get their import Auto white balance as they come near it or before they're exported. Edits of a
  photograph on a share are kept on the Mac and written after a pause, never lost if the lab stops.
- **Edits are never dropped** when a sidecar write fails for a passing reason (too many open files, a share not
  answering): the write is tried again, and a folder that couldn't be read for a moment isn't shown as missing
  (#16).
- **P and X take their mark off when pressed again**, in Develop and the film strip as on the contact sheet (#17).
- **The contact sheet's first tool is the pointer**: a click selects, a double-click opens, nothing gets picked
  by accident (#15).
- **TIFF exports use LZW**, which print software reads, or **no compression** at all (#18). The export panel's
  **colour space** is a choice of its own, for one photograph or many.
- **A recipe keeps the photograph's white balance** unless its Develop part brings one (#19).
- **Show Originals** shows every photograph as its file, undeveloped, in Develop, the film strip, the grid and the
  contact sheet, to compare with work done elsewhere (#20).
- **Hide JPEGs with a RAW** leaves out the JPEG of a RAW+JPEG pair in the strip, the grid and the sheet (#21).
- **Develop**: exposure over a fixed ±5 EV, Highlights and Shadows limited to their zones, Whites and Blacks, and
  a colour mixer. **Halation** follows spektrafilm's model by default.
- **Tone on the print**: Contrast picks a paper grade, Print Exposure is the enlarger's time in stops, and one
  **Auto** meters the negative as a printer does before the first strip. White balance **Film Light** develops
  under the light the film is made for. Auto Exposure keeps the brightest highlights within the film's headroom.
  Photographs edited before keep their look.
- **Library**: a Folder, Archive or file removed takes its photographs out of the Boxes too, and Undo brings
  everything back; a Folder removed from its Archive leaves the contact sheet at once.
- **Menus**: one name, one key and one place for each command; view toggles in View, photograph commands in
  Photo.

## 0.2.3 — the engine's own settings in Develop

- **Develop shows the rest of the engine's settings**, each only where it acts:
  - Camera: a **lens filter** (coloured filters' own transmission curves) and the diffusion filter's **core size**.
  - Grain: the negative's **base density**, where the grain starts.
  - Halation: **Highlights only** (on by default) chooses between the lab's model, where only the highlights
    glow, and the whole image spreading; each shows its own settings. The **spread per layer** (core, tail, tail
    weight) too.
  - DIR couplers: **same-layer and interlayer inhibition**, and the **knees** of a negative or a slide.
  - Enlarger: the **lamp** (Balance Print sets the filtration for another one), **Normalize exposure**, and the
    diffusion filter's core size.
  - **Film Glare** for film scanned directly; the Scanner's **viewing light** (as the stock, D50, D55, D65,
    tungsten).
  - The gamut compressors' fine settings, while they run.
- **Show mask** shows and hides the halation's mask at each click.
- **Export from the Lab** exports every selected photograph, not only the open one.

## 0.2.2 — exposure as shot, safer deletes, shorter menus

- **A new photograph develops as shot**, as bright as its camera made it: the camera's own exposure, with its
  per-camera baseline (the RAW decoder's, or a DNG's) and the lab's anchor, measured against the cameras' own
  JPEGs (Leica M11 within ±0.3 EV over 26 frames, sunny or not; Nikon Z f within ±0.3 EV) (#10). No meter is ever applied
  by itself any more: the old centre-weighted meter darkened sunlit frames by up to 1.6 EV.
- **Match camera brightness** (Settings › Photographs) is off for a new preference, and when on it starts from the
  exposure as shot.
- **Apply Auto Exposure** (was Auto Exposure) in the Photograph menu, the contact sheet's and Develop's menus, on the
  open photograph or the selected frames (one undo step): the new Scene meter averages the frame in stops without
  the sun and bright reflections, and corrects the exposure as shot part of the way (four fifths up, half down), so
  harsh light no longer darkens the subject. **Exposure as Shot** takes a selection back to the camera's own.
- A recipe never turns the meter on or off: the photograph keeps its own exposure unless the recipe's Brightness
  part is applied. Photographs edited before keep exactly their look.
- **Undo takes back only the last gesture** on the catalogue (a Stack, Add to Box, Remove…), never what an import
  changed since: an imported Folder no longer vanishes from its Archive on ⌘Z. In the Lab the status line shows the
  library filter ("Filtered · 4 of 12"), and a mark that hides a photograph says so (#11).
- **Photographs never reach the Trash unasked**: a Move import asks first, Space can't answer a delete, and Redo of
  a delete asks again (#14).
- **Recipes can be taken off** (None in the film card's Recipe menu); Reset Edits sits at the foot of the Lab panel
  and forgets the recipe; the contact sheet shows edited frames with their red dot.
- **Import chooses a film** for photographs without a recipe, with **Auto Exposure** and **Auto WB** ticks; a
  recipe's own white balance or brightness turns them off. Photographs already developed keep their development.
- **Simpler Library and Import**: the Catalog folds, a recipe menu, a new Box made at import, import progress in
  Settings.
- **Right-click menus kept short**: what's reached for stays at the root; the rest goes in drawers (View, More Edits,
  Marks, Boxes & Rolls, Rotate & Crop). No action lost.
- Shorter help texts.

## 0.2.1 — one engine, one recipe format and one sidecar with QLab

QLab, the iPhone camera, now develops with this lab's engine (the same code, at one commit), and the two apps share
their files (`docs/q-formats.md`).

- **Recipes are `.qrecipe` files**: still spektrafilm's format (they open in spektrafilm), plus a small header with a
  stable identifier, so the same recipe is the same on the Mac and on the iPhone. Your recipes are converted once with
  their identifiers; the former `.json` files are kept in `Presets/Before qrecipe/`. Export, bundles and imports
  write `.qrecipe`; a `.qrecipe` from QLab keeps its identifier.
- **Sidecars are `.qsidecar` files** (`IMG_0412.CR3.qsidecar`), the name QLab writes beside its photographs. Your
  `.qlick` files are still read and left as they are; the first change to a photograph writes its `.qsidecar`.
- Leica Monopan 50 has its 35mm edge print.
- **Auto White Balance and Auto Exposure** in the Photograph menu, the contact sheet's and Develop's menus: each RAW's
  own white balance as the lab finds it, and each photograph's exposure matched to the camera's rendering, on the
  open photograph or the selected frames (one undo step). JPEG and TIFF files keep their white balance.
- **Apply Recipe chooses what it takes from Develop**, group by group (White Balance, Brightness, Tone, Color,
  Detail) instead of one box: a recipe can be applied without its white balance, for instance.
- **Edit Recipe** (Recipes room, Edit…): a recipe's name, its look (kept or taken from the open photograph) and the
  Develop settings it carries, changed in place. Its identifier stays and its revision moves on, so QLab sees the
  change.
- **Import from the iPhone**: plug in an iPhone with QLab and "iPhone · QLab" appears among Import's sources. Its
  photographs come over the cable with their developments (`.qsidecar`), then join an Archive as any import does,
  a folder per day. If it's locked, or hasn't trusted this Mac yet, the lab says what to do. A photograph opens
  with QLab's film, versions and settings, and the film card names the recipe it was made with.
- **Delete from the iPhone after import** (Import's panel, off each time): once the copies are checked, QLab deletes
  those photographs the next time it opens, each only if it is the very file copied (its SHA-256).
- **The iPhone's transit folder** can be chosen in Settings › Upkeep (a disk with room, when the Mac's is small); the
  Mac's caches otherwise, or when that disk isn't there. It's emptied after each import, and what the catalogue
  imported already isn't copied over again.
- **Recipes with the iPhone**: while it's plugged in, the Recipes room shows QLab's recipes beside the lab's, and
  whether each is only on one side, the same, or changed on the iPhone, the Mac or both since they were last
  exchanged. Bring one to the Mac, send one to the iPhone, put one in place of the other (a rename made in QLab
  included), keep both, or delete one from the iPhone; or drag a recipe from one side to the other (it asks first
  when the side it lands on changed too). Nothing is exchanged on its own, nor with an import.
- **Import's checks act on the selection**: a frame's check, clicked in a selection of several, checks or unchecks
  the whole selection; the bar's Check and Uncheck act on the selection when there is one, on every frame shown
  otherwise. Before, the first touched the one frame and the second every frame.
- **QLab's developments before the import**: Import's grid, its loupe and the import's progress show each photograph
  as QLab developed it (its active version, through the lab's engine, in the background; the camera's preview until
  it's ready), with the name of its recipe. The loupe can show the camera's preview beside it (`\`).
- **Auto White Balance finds each photograph's own**: it used to fall back on the camera's preview, already balanced,
  and seemed to do nothing. Each RAW is now read As Shot first and balanced once; one opened before its turn in a
  batch gets its own as soon as it's developed.
- **Import's Type menu**: beside Show, when a source holds more than one kind of file (RAW, JPEG, TIFF…), show one kind
  only, or check one kind alone (RAW Only, JPEG Only…), which also sets the RAW + JPEG choice for pairs. Each frame
  keeps its own check.
- **Leave in Place takes only what's checked**: 10 photographs checked out of a folder of 200 now bring 10 into the
  Archive, not 200. The others are kept out of the lab (the files are untouched) and come back when checked later;
  Restore Removed Photos brings the rest.
- **The Library opens on the photograph in hand**: from the Lab or Print, ⌘1 shows the Folder, Box or Archive it was
  opened from, the photograph selected and in view.
- **Lighter exports**: HEIF has its own quality (90, at most 95; at 100 it weighed twice the RAW), JPEG starts at 92,
  the first format is JPEG and TIFF starts at 8 bits, compressed without loss (Deflate). Every file carries a print
  resolution (300 ppi) and, inside it, its film, paper, recipe, stars and the photographer's words. Print offers the
  lab's three orders (Proof, Scan, Print), and the line over Export gives the file's estimated weight. Batches keep
  every encoding choice (they dropped sharpening and metadata).

## 0.2.0 — the lab in three parts

A new version of the whole lab. Your `.qlick` sidecars and catalogues from 0.1.x are read and converted once, with
nothing moved on the disk.

- **Library · Lab · Print**: a switch at the top of the window (⌘1, ⌘2, ⌘3) chooses the part; the sidebar shows only
  what it needs. G goes from Develop to the contact sheet and back.
- **Catalogues, one at a time**: File › New, Open and Close Catalog (⌥⇧⌘W). Opening another closes everything of the
  one before; closing leaves the lab empty without quitting.
- **Archives**: your folders exactly as they are on the disk, at every depth, kept up to date. Nothing is sorted
  there and nothing is ever moved. Locate Folder… finds a folder that moved; a disk unplugged or a network share
  that stops answering is set aside without freezing the lab.
- **Boxes and Rolls**: Boxes gather photographs from any Archive and nest to any depth; Rolls hold frames in your own
  order and can carry a film or a recipe; Smart Rolls fill themselves from rules. Sorted by drag and drop (⌥ copies),
  every gesture undone with ⌘Z. A Box shows its Boxes and Rolls on a shelf, as archive boxes and film cartridges.
- **Import**: Copy, Move or Leave in Place; always into an Archive, optionally a Box or a Roll; folders and file names
  by pattern, with an example; duplicates and unreadable files flagged; a folder card (film, camera, notes).
- **Finding photographs**: All Photographs, Last Import, Picks, By Date; search by field (`film:portra iso:>800`),
  filters, keywords, title and caption, burst stacks, Auto Advance.
- **Remove…**: one dialog to take photographs out of a Box or of the catalogue. Deleting files from the disk is a
  separate choice that asks twice. Move to Trash is gone.
- **Develop**: the film card (film, paper, recipe) folds to one line; Develop and Emulsion tabs, sections that fold;
  Auto Straighten in the engine (plumb lines, then the horizon).
- **Recipes and Stocks**: favourites and hidden films, papers and recipes; several recipes shared as one
  `.qlickrecipes` file.
- **Print**: the photograph as it will be printed, the output colour space with a soft proof, out-of-gamut marks and a
  gamut diagram, image size and border. The printable contact sheet keeps your red pencil marks.
- **The look**: the lab's own fine-line pictograms, QLab's red, Liquid Glass panels, or Settings › Interface ›
  Solid surfaces for solid black. Every selected frame wears the red pencil; View › Pencil Marks hides them.
- **Speed**: the next frames are developed ahead as you step through a roll (a frame shows in 5 ms instead of 46 ms),
  and less memory is used.

## 0.1.4

- **Halation from the highlights**: only bright lights feed it now, leaving a red rim on the darker side of their
  edges, as on film; the rest of the frame is untouched. Develop › Halation gains Highlight gain (gives clipped
  lights back their strength), Threshold and Softness, and Amount goes to 5. Grain's Amount goes to 600%.
- **Background work**: the status pill counts photographs, each proxy made once and never more than the cache
  keeps. Clicking it opens the list of the work under way, each with its progress and a stop button; Stop All (also
  in the Lab menu) stops everything. Build Thumbnails puts the chosen photographs first.
- **Thumbnails from another computer**: the pictures read from the photographs are kept on this Mac, so a folder on
  the network is read once, not again at every scroll. Build Thumbnails reads them first ("Reading thumbnails"),
  then makes proxies and develops.

## 0.1.3

- **Grain and Halation presets**: each section has its own list of presets, holding only the ones you save. Picking
  one changes only that section, on every selected photograph at once; the contact sheet's menu has them too.
- **Monochrome grain**: Grain can be colourless on a colour film.
- **Halation › Show mask**: shows the halation alone, to see what it does and where. Never saved or exported.
- **No film**: develops with no film. With a paper, the photograph is read as a scanned negative and printed; with
  no paper, the image stays as it is and only the effects (grain, halation, diffusion) are added.
- **Recipes and Develop**: a recipe can also keep chosen Develop settings (white balance, brightness, tone…), and one
  tick box says whether applying it applies them too.
- **Imports with a recipe are there at once**: the photographs join their project straight away; their edits are
  written, their proxies made and their own white balance found in the background ("Saving edits" and "Making
  proxies" in the sidebar).
- **Thumbnails**: proxies are made first, at import and when a folder opens, and thumbnails develop from them in a
  fraction of a second, also after a preset on many photographs. A recipe on thousands of frames applies at once,
  shows its progress and can be stopped; a new one replaces the one still running.
- **Before / After zoomed in**: the original is as sharp as the developed photograph at 100%.
- **Develop panel**: a module's arrow opens all its controls; "Hide" folds it back to the few that matter most.
- **One language**: menus and dialogs provided by macOS no longer appear in French on an English Mac; the app is in
  English throughout.

## 0.1.2 — fixes from users' reports

- **Import, Add in Place**: Add now shows its progress (the film strip or the list, the counter, the time left,
  Stop) and makes the project as the photographs are added, instead of seeming to do nothing. It ends with what was
  added and a button to open the contact sheet. Copy and Move say "Getting ready…" and why they can't start.
- **Thumbnails from a slow disk**: a frame scrolled away no longer keeps the disk busy reading its thumbnail, so the
  import, the contact sheet and the progress show quickly even from a network disk.
- **Quitting never freezes**: the lab no longer waits with Quit greyed. It saves, then quits by itself; after a few
  seconds it says what it's still writing and offers Quit Now.
- **Removing a project** asks first, closes its contact sheet and removes its previews from the cache. Photographs
  and their marks stay where they are.
- **Sidebar**: a project's arrow only folds and unfolds its rolls; it no longer opens the whole project.
- **Previews folder**: the contact sheet's thumbnails now follow the folder chosen for the previews (another disk).
- **Proxies**: Settings › Upkeep › Make proxies offers Never, and says plainly when they're made.
- **Settings**: Remove All App Data and Quit is gone.

## 0.1.1

- **Print Diffusion**: the diffusion filters (Black Pro-Mist, Glimmerglass, Pro-Mist, CineBloom) can now go under the
  enlarger's lens too, in the Print section, as well as on the camera. On the print, the shadows bleed softly into
  the lighter parts, the way a darkroom diffuser works.

## 0.1.0 — first public version

Qlick Lab's first release as an open-source project.

- Develops photographs through spektrafilm's spectral film simulation, on the GPU, with about sixty film stocks and
  papers.
- Contact sheet in 135 film strips, red grease-pencil marks, ratings, filters, light table, loupe and printing to PDF.
- Projects, rolls and catalogues (`.qlicklab`), import from memory cards, compare, recipes, versions.
- Each photograph's edits in a `.qlick` file beside it. Originals are never changed.
- Export to JPEG, TIFF or PNG (8 or 16 bits, ICC profile), one at a time or in batches, and LUT export.
- Liquid Glass interface on macOS 26, with customisable shortcuts.
- Support Qlick Lab… in the menu, and a single coffee question after 50 exported photographs.
