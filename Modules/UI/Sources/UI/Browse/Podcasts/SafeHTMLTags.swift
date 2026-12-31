import Foundation

// MARK: - Tag representation

enum HTMLTag: UInt8 {
    case b
    case strong
    case i
    case em
    case underline
    case anchor
    case br
    case paragraph
    case div
    case ul
    case ol
    case li
    case blockquote
    case h1
    case h2
    case h3
    case h4
    case h5
    case h6
}

enum RawTextTag: UInt8 {
    case script
    case style
    case head
    case title
    case noscript
}

enum TagEvent {
    case open(HTMLTag, href: URL?)
    case close(HTMLTag)
}
