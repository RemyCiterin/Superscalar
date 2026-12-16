void memcpy(void* dst, const void* src, int size) {
  for (int i=0; i < size; i++) ((char*)dst)[i] = ((char*)src)[i];
}
