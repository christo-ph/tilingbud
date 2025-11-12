// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MachOSymbols.swift
//  TilingBud
//
//  Finds symbols that are not exported (local/static functions) in an image that
//  is already loaded into this process, by walking the image's in-memory symbol
//  table. dlsym cannot see such symbols. The window-move operation of SkyLight is
//  one of them.
//
//  The lookup only reads memory of already-loaded, system-provided images and
//  validates every offset before use; if the layout is not what is expected it
//  returns nil so the dependent capability is disabled.
//

import Foundation
import MachO

nonisolated enum MachOSymbols {

    /// Finds the address of a symbol in the loaded image whose path ends with `imageSuffix`.
    ///
    /// - Parameters:
    ///   - name: Symbol name as stored in the symbol table (includes the leading underscore of C symbols)
    ///   - imageSuffix: Path suffix of the image, e.g. "/SkyLight"
    /// - Returns: The relocated address, or nil if the image or symbol is not found
    static func address(ofSymbol name: String, inImageWithSuffix imageSuffix: String) -> UnsafeMutableRawPointer? {
        for index in 0..<_dyld_image_count() {
            guard let imageName = _dyld_get_image_name(index),
                  String(cString: imageName).hasSuffix(imageSuffix),
                  let header = _dyld_get_image_header(index) else {
                continue
            }
            return findSymbol(name, header: header, slide: _dyld_get_image_vmaddr_slide(index))
        }
        return nil
    }

    private static func findSymbol(
        _ name: String,
        header: UnsafePointer<mach_header>,
        slide: Int
    ) -> UnsafeMutableRawPointer? {
        guard header.pointee.magic == MH_MAGIC_64 else { return nil }
        let header64 = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)

        // Locate the __LINKEDIT segment and the symbol table command
        var linkedit: segment_command_64?
        var symtab: symtab_command?
        var command = UnsafeRawPointer(header64).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header64.pointee.ncmds {
            let base = command.assumingMemoryBound(to: load_command.self).pointee
            guard base.cmdsize >= MemoryLayout<load_command>.size else { return nil }
            switch base.cmd {
            case UInt32(LC_SEGMENT_64):
                var segment = command.assumingMemoryBound(to: segment_command_64.self).pointee
                let segmentName = withUnsafeBytes(of: &segment.segname) {
                    String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
                }
                if segmentName == "__LINKEDIT" { linkedit = segment }
            case UInt32(LC_SYMTAB):
                symtab = command.assumingMemoryBound(to: symtab_command.self).pointee
            default:
                break
            }
            command = command.advanced(by: Int(base.cmdsize))
        }

        guard let linkedit, let symtab, symtab.nsyms > 0 else { return nil }

        // Symbol and string tables are addressed by file offset; convert through __LINKEDIT
        let linkeditBase = Int(bitPattern: UInt(linkedit.vmaddr)) + slide - Int(linkedit.fileoff)
        guard let symbols = UnsafeRawPointer(bitPattern: linkeditBase + Int(symtab.symoff)),
              let strings = UnsafeRawPointer(bitPattern: linkeditBase + Int(symtab.stroff)) else {
            return nil
        }

        for symbolIndex in 0..<Int(symtab.nsyms) {
            let entry = symbols.advanced(by: symbolIndex * MemoryLayout<nlist_64>.size)
                .assumingMemoryBound(to: nlist_64.self).pointee
            guard entry.n_un.n_strx > 0, entry.n_un.n_strx < symtab.strsize,
                  (entry.n_type & UInt8(N_TYPE)) == UInt8(N_SECT) else {
                continue
            }
            let symbolName = strings.advanced(by: Int(entry.n_un.n_strx)).assumingMemoryBound(to: CChar.self)
            if strcmp(symbolName, name) == 0 {
                return UnsafeMutableRawPointer(bitPattern: Int(bitPattern: UInt(entry.n_value)) + slide)
            }
        }
        return nil
    }
}
