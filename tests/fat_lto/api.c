__attribute__((visibility("hidden"))) int fat_lto_answer(void);
int exported_answer(void) { return fat_lto_answer(); }
