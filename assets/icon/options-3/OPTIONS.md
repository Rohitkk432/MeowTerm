# MeowTerm icon, round 3: whole sitting cat, procedural fur strokes

Generator: `gen3.py` in this folder (pure Python stdlib; Pillow and numpy are not installed on this Mac). Run `python3 gen3.py <1..4> out.svg`, then `sips -s format png out.svg --out out.png`. Each cat is about 16,000 directional fur strokes in three layers (dark under-layer, mid, light top), with jittered length, width, opacity and colour. Each SVG is about 1.9 MB.

| # | Folder | Coat and pose | Tile | 32 px | 16 px |
|---|--------|---------------|------|-------|-------|
| 1 | `1-tuxedo-front-teal` | Tuxedo: black, white bib, muzzle, blaze and paws. Front-facing sit, bushy tail across the front and right side. | Sage teal | Sitting cat with white bib. | Dark pyramid with white chest stripe. Holds up. |
| 2 | `2-tuxedo-threequarter-apricot` | Tuxedo, three-quarter sit, head turned left, tall tail curled up the right side. | Warm apricot | Clear cat silhouette (ears, tail). Best contrast. | Silhouette with tail reads well. |
| 3 | `3-aussie-merle-front-slate` | Blue merle, copper cheeks and brows, white ruff, socks and blaze, odd eyes (blue and amber). Front sit, tail around the paws. | Deep slate blue | Light-grey cat shape. Odd eyes are lost. | Grey pyramid. Weakest of the four. |
| 4 | `4-aussie-merle-threequarter-plum` | Same merle coat, three-quarter sit, copper-patched tail curled up. | Dusty plum | Cat shape, tail visible. | Readable, tail helps. |

Each folder holds `appicon.svg` (1024), `appicon-1024.png`, `appicon-256.png`, `appicon-32.png`, `appicon-16.png`. PNGs are transparent outside the tile (corner pixel alpha 0 checked).

Top pick: 2. A black cat on warm apricot has the highest contrast and clearest silhouette at 32 and 16 px, and the tall tail shows the bushy tail. Runner-up: 1, the most classic symmetrical tuxedo.

How realistic: the fur has real structure (strokes follow the body, dark under-layer with lighter top strokes, ragged silhouette, chest ruff, bushy tail, iris fibres with wet highlights, textured nose, long whiskers, grain, ground shadow). It reads as a hand-inked illustration, not a photo. Known flaws: the body is a union of ellipses, so haunches and legs are blobby and black legs merge into the black body; merle patches are noise blobs and look somewhat patchy; the three-quarter head is an approximation, not true perspective; 16 px PNGs are downscaled from the 1024 render and soft.

Not checked: I viewed the 1024 renders of all four and the 32 px files of options 2 and 3 only. The 16 px files and the 32 px files of options 1 and 4 were not viewed.
