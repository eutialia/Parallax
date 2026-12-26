#include "FontFacts.h"
#include <string.h>
#include <Libharfbuzz/harfbuzz/hb.h>
#include <Libharfbuzz/harfbuzz/hb-ot.h>

bool font_facts(const char *path, const char *family, FontFacts *out) {
    hb_blob_t *file = hb_blob_create_from_file(path);
    bool found = false;
    for (unsigned index = 0; index < hb_face_count(file) && !found; index++) {
        hb_face_t *face = hb_face_create(file, index);
        char name[128];
        unsigned length = sizeof name;
        hb_ot_name_get_utf8(face, HB_OT_NAME_ID_FONT_FAMILY, hb_language_from_string("en", -1), &length, name);
        if (strcmp(name, family) == 0) {
            hb_font_t *font = hb_font_create(face);
            hb_set_t *coverage = hb_set_create();
            out->unitsPerEm = hb_face_get_upem(face);
            hb_ot_metrics_get_position(font, HB_OT_METRICS_TAG_HORIZONTAL_CLIPPING_ASCENT, &out->winAscent);
            hb_ot_metrics_get_position(font, HB_OT_METRICS_TAG_HORIZONTAL_CLIPPING_DESCENT, &out->winDescent);
            hb_face_collect_unicodes(face, coverage);
            out->coverage = coverage;
            hb_font_destroy(font);
            found = true;
        }
        hb_face_destroy(face);
    }
    hb_blob_destroy(file);
    return found;
}

bool font_covers(const void *coverage, uint32_t scalar) { return hb_set_has(coverage, scalar); }
