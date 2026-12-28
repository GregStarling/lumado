function adapter(clipboard, ClipboardItem, nativeImage) {
  return {
    async writeImage(image) {
      const png = image.toPNG()
      await clipboard.write([new ClipboardItem({ 'image/png': new Blob([png], { type: 'image/png' }) })])
    },
    async readImage() {
      for (const part of await clipboard.read()) {
        if (part.types.includes('image/png')) {
          const blob = await part.getType('image/png')
          return nativeImage.createFromBuffer(Buffer.from(await blob.arrayBuffer()))
        }
      }
      return nativeImage.createEmpty()
    },
    writeText: (text) => clipboard.writeText(text),
  }
}
module.exports = { adapter }
